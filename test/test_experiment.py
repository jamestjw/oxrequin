import json
import os
import tempfile
import unittest
from collections.abc import Sequence
from datetime import UTC, datetime
from pathlib import Path
from unittest.mock import patch

import experiment
from compare_bench import Bench, Case
from experiment import StartOptions
from pydantic import ValidationError
from records import (
    CHECKPOINT,
    Effort,
    Manifest,
    PendingMatch,
    Report,
    ScoredMatch,
    Side,
    Sides,
    Statistics,
    TacticalSummary,
    Timing,
    UnscoredMatch,
)

STATISTICS = Statistics(
    wins=1,
    losses=2,
    draws=5,
    penta_WW=0,
    penta_WD=1,
    penta_WL=0,
    penta_DD=2,
    penta_LD=1,
    penta_LL=0,
)


def report() -> Report:
    return Report(
        created=datetime(2026, 12, 30, tzinfo=UTC),
        commits=Sides(baseline="a" * 40, candidate="b" * 40),
        preset="smoke",
        sprt=None,
        suite="all",
        tests="passed",
        perft_depth=4,
        benchmark=Sides(
            baseline=Timing(median_seconds=0.5, samples=[0.5], nodes=10),
            candidate=Timing(median_seconds=0.25, samples=[0.25], nodes=9),
        ),
        tactics=TacticalSummary(
            limit="depth 7",
            positions=14,
            solved=Sides(baseline=12, candidate=13),
            common_solves=12,
            to_stable=Sides(
                baseline=Effort(nodes=1, cpu_ms=1.5),
                candidate=Effort(nodes=2, cpu_ms=2.5),
            ),
            gains=["saavedra"],
            regressions=[],
            past_threefold=Sides(baseline=[], candidate=[]),
        ),
        match=PendingMatch(status="pending"),
    )


def bench(nodes: int, seconds: float) -> Bench:
    case = Case(
        name="test",
        depth=5,
        requested_depth=5,
        rule50=0,
        best="e2e4",
        score=0,
        nodes=nodes,
    )
    return Bench(cases=[case], seconds=seconds)


class MatchTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.match = self.root / "match"
        self.fastchess = self.root / "fastchess"
        self.fastchess.write_text("fastchess")
        self.options = StartOptions(
            action="start",
            fastchess="fastchess",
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

    def prepare(self, **changes: object) -> list[str]:
        def output(*_args: str | Path) -> str:
            return "version"

        def resolve(ref: str) -> str:
            return ref

        def build(
            commit: str, directory: Path, side: Side, *, checks: bool = False
        ) -> None:
            (directory / side).write_text(commit)

        options = StartOptions.model_validate(dict(self.options) | changes)
        with (
            patch.object(experiment, "output", output),
            patch.object(experiment, "resolve", resolve),
            patch.object(experiment, "build", build),
        ):
            return experiment.prepare(options, self.fastchess).options

    def finish(self, *, resumable: bool) -> None:
        reason = "interrupted" if resumable else "completed"
        started = {"event": "tournament_started", "schema": 1}
        finished = {
            "event": "tournament_finished",
            "reason": reason,
            "resumable": resumable,
        }
        (self.match / "events").write_text(
            json.dumps(started) + "\n" + json.dumps(finished) + "\n"
        )
        experiment.finish(self.match, "events")

    def saved_report(self) -> Report:
        return Report.model_validate_json((self.match / "report.json").read_bytes())

    def test_paired_smoke(self) -> None:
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

    def test_freeze_candidate_network_and_verify_both_engines(self) -> None:
        weights = self.root / "weights"
        with self.assertRaisesRegex(SystemExit, "Missing candidate network"):
            self.prepare(candidate_net=weights)
        weights.write_bytes(b"frozen")
        with patch.object(experiment, "verify_network") as verify:
            opts = self.prepare(candidate_net=weights)
        manifest = Manifest.model_validate_json(
            (self.match / "manifest.json").read_bytes()
        )
        verify.assert_called_once_with(self.match, manifest.network_blake2b)
        self.assertEqual(opts[3:5], ["args=--eval-file candidate.nnue", "-engine"])
        network = self.match / "candidate.nnue"
        self.assertEqual(network.read_bytes(), b"frozen")
        self.assertEqual(manifest.sha256[network.name], experiment.digest(network))
        (self.match / "match.json").write_text("{}")
        self.finish(resumable=True)
        network.write_bytes(b"changed")
        with self.assertRaisesRegex(SystemExit, "candidate.nnue changed"):
            experiment.resume(self.match, self.fastchess)

    def test_refuse_classical_fallback(self) -> None:
        for side in ("baseline", "candidate"):
            engine = self.root / side
            engine.write_text("#!/bin/sh\nprintf 'id name requin\\nuciok\\nreadyok\\n'")
            engine.chmod(0o755)
        with self.assertRaisesRegex(SystemExit, "candidate did not confirm"):
            experiment.verify_network(self.root, "fingerprint")

    def test_match_isolates_engine_environment(self) -> None:
        self.match.mkdir()
        self.fastchess.write_text('#!/bin/sh\nenv > "$PWD/environment"\nexit 3\n')
        self.fastchess.chmod(0o755)
        settings = {
            "OXREQUIN_EVAL_FILE": "untracked.nnue",
            "OXREQUIN_SYZYGY_PATH": "/tables",
        }
        with patch.dict(os.environ, settings):
            self.assertEqual(experiment.run(self.match, self.fastchess, []), 3)
            self.assertEqual(os.environ["OXREQUIN_EVAL_FILE"], "untracked.nnue")
        environment = (self.match / "environment").read_text()
        self.assertNotIn("OXREQUIN_EVAL_FILE", environment)
        self.assertIn("OXREQUIN_SYZYGY_PATH=/tables", environment)

    def test_report_after_resume(self) -> None:
        self.prepare()
        annotated = report().model_dump(mode="json") | {"note": "kept"}
        (self.match / "report.json").write_text(json.dumps(annotated))
        state = {"stats": {"Candidate vs Baseline": dict(STATISTICS)}, "other": 1}
        for interrupted in (True, False):
            (self.match / "match.json").write_text(json.dumps(state))
            self.finish(resumable=interrupted)
            saved = self.saved_report()
            match = saved.match
            assert isinstance(match, ScoredMatch)
            self.assertEqual((match.wins, match.losses, match.draws), (1, 2, 5))
            self.assertEqual(
                match.status, "interrupted" if interrupted else "completed"
            )
            self.assertEqual(saved.tactics, report().tactics)
            self.assertEqual(saved.model_extra, {"note": "kept"})
            self.assertEqual((self.match / "resume.json").exists(), interrupted)

    def test_report_without_finished_games(self) -> None:
        self.prepare()
        (self.match / "report.json").write_text(report().to_json())
        (self.match / "match.json").write_text("{}")
        self.finish(resumable=True)
        self.assertEqual(
            self.saved_report().match,
            UnscoredMatch(status="interrupted", resumable=True),
        )

    def test_missing_final_event(self) -> None:
        self.match.mkdir()
        for events in ("", '{"event":"tournament_started","schema":1}\n', "{"):
            (self.match / "events").write_text(events)
            with self.assertRaisesRegex(SystemExit, "No final tournament event"):
                experiment.finish(self.match, "events")

    def test_history_rows(self) -> None:
        pending = "aaaaaaaaa -> bbbbbbbbb | all depth 7 | 12/14 -> 13/14 | "
        pending += "0.5000 -> 0.2500 | smoke pending | ?-?-?"
        self.assertEqual(
            experiment.history_row("run-1", report()), f"run-1 | {pending}"
        )
        scored = ScoredMatch.model_validate(
            {"status": "completed", "resumable": False} | dict(STATISTICS)
        )
        finished = report().model_copy(update={"match": scored})
        self.assertTrue(
            experiment.history_row("run-1", finished).endswith(
                "smoke completed | 1-2-5"
            )
        )

    def test_reports_reject_mistyped_values(self) -> None:
        for change in ({"preset": "blitz"}, {"perft_depth": "4"}, {"created": "today"}):
            saved = json.dumps(report().model_dump(mode="json") | change)
            with self.subTest(change=change), self.assertRaises(ValidationError):
                Report.model_validate_json(saved)

    def test_benchmark_allows_search_changes_between_revisions(self) -> None:
        results = {
            "baseline-0": bench(12, 1),
            "candidate-0": bench(9, 2),
            "candidate-1": bench(9, 3),
            "baseline-1": bench(12, 4),
        }

        def run(
            binary: Path, args: Sequence[str], output: Path, *, env: dict[str, str]
        ) -> Bench:
            return results[output.stem]

        with patch.object(experiment.compare_bench, "run", run):
            timings = experiment.benchmark(self.root, 2)
            self.assertEqual(timings.baseline.samples, [1, 4])
            self.assertEqual(timings.candidate.nodes, 9)
            results["candidate-1"] = bench(8, 3)
            with self.assertRaisesRegex(ValueError, "Inconsistent"):
                experiment.benchmark(self.root, 2)

    def test_explicit_book_and_bounds(self) -> None:
        book = self.root / "book.epd"
        book.write_text("7k/5Q2/6K1/8/8/8/8/8 w - -\n")
        opts = self.prepare(book=book, preset="stc", pairs=1, sprt="non-regression")
        for opt in ["format=epd", "tc=5+0.05", "elo0=-5", "elo1=0", "model=normalized"]:
            self.assertIn(opt, opts)
        self.assertFalse(any(opt.startswith("depth=") for opt in opts))

    def test_disjoint_opening_sets(self) -> None:
        development, count = experiment.prepare_book(self.root, None, holdout=False)
        self.assertEqual(count, 1500)
        self.prepare(holdout=True, pairs=500)
        a = development.read_text().splitlines()
        b = (self.match / "book.epd").read_text().splitlines()
        self.assertEqual(len(b), 500)
        self.assertEqual(len(set(a + b)), 2000)
        self.assertEqual(a + b, experiment.DEFAULT_BOOK.read_text().splitlines())

    def test_custom_pgn_preserves_history(self) -> None:
        book = self.root / "custom.pgn"
        book.write_text('[Event "Test"]\n\n1. e4 e5 *\n')
        self.assertIn("format=pgn", self.prepare(book=book, pairs=1))
        self.assertEqual((self.match / "book.pgn").read_bytes(), book.read_bytes())

    def test_no_book_recycling(self) -> None:
        with self.assertRaisesRegex(SystemExit, "openings"):
            self.prepare(pairs=1501)

    def test_resume_requires_saved_unchanged_inputs(self) -> None:
        self.prepare()
        with self.assertRaisesRegex(SystemExit, "No resumable"):
            experiment.resume(self.match, self.fastchess)
        (self.match / "match.json").write_text("{}")
        (self.match / "games.pgn").write_text("games")
        self.finish(resumable=True)
        saved = CHECKPOINT.validate_json((self.match / "resume.json").read_bytes())
        self.assertEqual(list(saved), ["match.json", "manifest.json", "games.pgn"])
        self.assertIn("stats=true", experiment.resume(self.match, self.fastchess))
        names = ("candidate", "baseline", "book.epd", *saved)
        for path in [self.fastchess, *(self.match / name for name in names)]:
            data = path.read_bytes()
            path.write_bytes(data + b"x")
            with self.assertRaisesRegex(SystemExit, "changed"):
                experiment.resume(self.match, self.fastchess)
            path.write_bytes(data)


class OptionsTest(unittest.TestCase):
    def parse(self, *arguments: str) -> object:
        parsed = experiment.argument_parser().parse_args(arguments)
        return experiment.OPTIONS.validate_python(vars(parsed))

    def test_each_command_has_its_own_options(self) -> None:
        start = self.parse("start", "run-1", "--base", "main", "--sprt", "gain")
        assert isinstance(start, StartOptions)
        self.assertEqual(start.directory, Path("run-1"))
        self.assertEqual((start.pairs, start.sprt, start.book), (4, "gain", None))
        run = self.parse("run", "run-1", "--base", "main", "--movetime", "200")
        assert isinstance(run, experiment.RunOptions)
        self.assertEqual(str(run.limit()), "movetime 200")
        self.assertEqual(
            self.parse("history", "runs"),
            experiment.HistoryOptions(action="history", directory=Path("runs")),
        )


if __name__ == "__main__":
    unittest.main()
