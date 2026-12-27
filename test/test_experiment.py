import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bin"))
import experiment


class MatchTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.match = self.root / "match"
        self.fastchess = self.root / "fastchess"
        self.fastchess.write_text("fastchess")
        self.args = SimpleNamespace(
            base="old",
            candidate="new",
            candidate_net=None,
            directory=self.match,
            book=None,
            holdout=False,
            preset="smoke",
            seed=123,
            pairs=4,
            jobs=2,
            sprt=None,
        )

    def prepare(self):
        with (
            patch.object(experiment, "output", return_value="version"),
            patch.object(experiment, "resolve", side_effect=lambda ref: ref),
            patch.object(
                experiment,
                "build",
                side_effect=lambda ref, path, **kw: path.write_text(ref),
            ),
        ):
            return experiment.prepare(self.args, self.fastchess)

    def test_paired_smoke(self):
        opts = self.prepare()
        self.assertIn("-repeat", opts)
        self.assertEqual(opts[opts.index("-report") + 1], "penta=true")
        self.assertIn("format=epd", opts)
        self.assertEqual(opts[opts.index("-srand") + 1], "123")
        self.assertEqual(opts[opts.index("-rounds") + 1], "4")
        self.assertEqual(opts[1], "cmd=./candidate")
        self.assertIn("tc=2+0.02", opts)
        self.assertNotIn("-sprt", opts)
        self.assertFalse(any("eval-file" in arg for arg in opts))
        with self.assertRaises(SystemExit):
            self.prepare()

    def test_freeze_candidate_network_and_verify_both_engines(self):
        self.args.candidate_net = self.root / "weights"
        with self.assertRaisesRegex(SystemExit, "Missing candidate network"):
            self.prepare()
        self.args.candidate_net.write_bytes(b"frozen")
        with patch.object(experiment, "verify_network") as verify:
            opts = self.prepare()
        manifest = json.loads((self.match / "manifest.json").read_text())
        verify.assert_called_once_with(self.match, manifest["network_blake2b"])
        self.assertEqual(opts[3:5], ["args=--eval-file candidate.nnue", "-engine"])
        network_path = self.match / "candidate.nnue"
        self.assertEqual(network_path.read_bytes(), b"frozen")
        self.assertEqual(
            manifest["sha256"][network_path.name], experiment.digest(network_path)
        )
        (self.match / "match.json").write_text("{}")
        (self.match / "events").write_text(
            json.dumps({"event": "tournament_finished", "resumable": True})
        )
        experiment.finish(self.match, "events")
        network_path.write_bytes(b"changed")
        with self.assertRaisesRegex(SystemExit, "candidate.nnue changed"):
            experiment.resume(self.match, self.fastchess)

    def test_refuse_classical_fallback(self):
        with (
            patch.object(
                experiment.subprocess,
                "check_output",
                return_value="id name requin\nuciok\nreadyok\n",
            ),
            self.assertRaisesRegex(SystemExit, "candidate did not confirm"),
        ):
            experiment.verify_network(self.root, "fingerprint")

    def test_match_isolates_engine_environment(self):
        self.prepare()
        argv = ["experiment.py", "start", str(self.match), "--base", "old"]
        settings = {
            "OXREQUIN_EVAL_FILE": "untracked.nnue",
            "OXREQUIN_SYZYGY_PATH": "/tables",
        }
        with (
            patch.dict(os.environ, settings),
            patch.object(sys, "argv", argv),
            patch.object(experiment.shutil, "which", return_value=str(self.fastchess)),
            patch.object(experiment, "prepare", return_value=[]),
            patch.object(experiment.subprocess, "Popen", side_effect=OSError) as launch,
        ):
            with self.assertRaises(OSError):
                experiment.main()
            env = launch.call_args.kwargs["env"]
            self.assertNotIn("OXREQUIN_EVAL_FILE", env)
            self.assertEqual(env["OXREQUIN_SYZYGY_PATH"], "/tables")
            self.assertEqual(os.environ["OXREQUIN_EVAL_FILE"], "untracked.nnue")

    def test_report_after_resume(self):
        self.prepare()
        report = self.match / "report.json"
        report.write_text('{"tests":"passed"}')
        (self.match / "match.json").write_text(
            '{"stats":{"Candidate vs Baseline":{"wins":1}}}'
        )
        for interrupted in (True, False):
            event = {
                "event": "tournament_finished",
                "resumable": interrupted,
                "reason": "interrupted" if interrupted else "completed",
            }
            (self.match / "events").write_text(json.dumps(event))
            experiment.finish(self.match, "events")
            data = json.loads(report.read_text())
            self.assertEqual(data["tests"], "passed")
            self.assertEqual(data["match"]["wins"], 1)
            self.assertEqual(data["match"]["status"], event["reason"])
            self.assertEqual((self.match / "resume.json").exists(), interrupted)

    def test_benchmark_allows_search_changes_between_revisions(self):
        before = [("test", {"nodes": "12"})]
        after = [("test", {"nodes": "9"})]
        with patch.object(
            experiment.compare_bench,
            "run",
            side_effect=[(before, 1), (after, 2), (after, 3), (before, 4)],
        ):
            report = experiment.benchmark(self.root, 2)
        self.assertEqual(report["baseline"]["samples"], [1, 4])
        self.assertEqual(report["candidate"]["nodes"], 9)

    def test_explicit_book_and_bounds(self):
        self.args.book = self.root / "book.epd"
        self.args.book.write_text("7k/5Q2/6K1/8/8/8/8/8 w - -\n")
        self.args.preset = "stc"
        self.args.pairs = 1
        self.args.sprt = "non-regression"
        opts = self.prepare()
        for opt in ["format=epd", "tc=5+0.05", "elo0=-5", "elo1=0", "model=normalized"]:
            self.assertIn(opt, opts)
        self.assertFalse(any(opt.startswith("depth=") for opt in opts))

    def test_disjoint_opening_sets(self):
        development, n = experiment.prepare_book(self.root, None, holdout=False)
        self.assertEqual(n, 1500)
        self.args.holdout = True
        self.args.pairs = 500
        self.prepare()
        a = development.read_text().splitlines()
        b = (self.match / "book.epd").read_text().splitlines()
        self.assertEqual(len(b), 500)
        self.assertEqual(len(set(a + b)), 2000)
        self.assertEqual(a + b, experiment.DEFAULT_BOOK.read_text().splitlines())

    def test_custom_pgn_preserves_history(self):
        self.args.book = self.root / "custom.pgn"
        self.args.book.write_text('[Event "Test"]\n\n1. e4 e5 *\n')
        self.args.pairs = 1
        self.assertIn("format=pgn", self.prepare())
        self.assertEqual(
            (self.match / "book.pgn").read_bytes(), self.args.book.read_bytes()
        )

    def test_no_book_recycling(self):
        self.args.pairs = 1501
        with self.assertRaisesRegex(SystemExit, "openings"):
            self.prepare()

    def test_resume_requires_saved_unchanged_inputs(self):
        self.prepare()
        with self.assertRaisesRegex(SystemExit, "No resumable"):
            experiment.resume(self.match, self.fastchess)
        (self.match / "match.json").write_text("{}")
        (self.match / "games.pgn").write_text("games")
        (self.match / "events").write_text(
            json.dumps(
                {
                    "event": "tournament_finished",
                    "resumable": True,
                }
            )
        )
        experiment.finish(self.match, "events")
        self.assertIn("stats=true", experiment.resume(self.match, self.fastchess))
        for path in [
            self.fastchess,
            *(
                self.match / name
                for name in [
                    "manifest.json",
                    "candidate",
                    "baseline",
                    "book.epd",
                    "match.json",
                    "games.pgn",
                ]
            ),
        ]:
            data = path.read_bytes()
            path.write_bytes(data + b"x")
            with self.assertRaisesRegex(SystemExit, "changed"):
                experiment.resume(self.match, self.fastchess)
            path.write_bytes(data)


if __name__ == "__main__":
    unittest.main()
