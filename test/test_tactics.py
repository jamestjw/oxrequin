import tempfile
import unittest
from pathlib import Path

import chess
import tactics
from records import Score, Search, TacticalReport, TacticalResult
from tactics import Case, Limit


def output(*lines: str) -> str:
    searches = [
        f"info depth {i} score cp 0 nodes {100 * i} nps 10000 pv {line}"
        for i, line in enumerate(lines, 1)
    ]
    return "\n".join([*searches, f"bestmove {lines[-1].split()[0]}"])


def case(*expected: str, name: str = "start") -> Case:
    return Case(name=name, board=chess.Board(), expected=list(expected))


def depth(value: int) -> Limit:
    return Limit(kind="depth", value=value)


class TacticsTest(unittest.TestCase):
    def test_first_and_stable(self) -> None:
        text = output("e2e4", "d2d4", "e2e4", "e2e4")
        result = tactics.read_search(text, case("e2e4"), depth(4))
        assert result.first and result.stable
        self.assertEqual(result.first.depth, 1)
        self.assertEqual(result.stable.depth, 3)
        self.assertEqual(result.stable.cpu_ms, 30)
        self.assertEqual(result.stable.score, Score(kind="cp", value=0))
        self.assertIsNone(result.max_seldepth)
        missed = tactics.read_search(
            text, case("d2d4"), Limit(kind="movetime", value=200)
        )
        self.assertIsNone(missed.stable)
        self.assertFalse(missed.solved)

    def test_full_history(self) -> None:
        cases = {case.name: case for case in tactics.load("all")}
        self.assertCountEqual(cases["promotion-mate"].expected, ["f7f8q", "f7f8r"])
        threefold = cases["threefold"]
        self.assertEqual(threefold.board.ply(), 36)
        self.assertTrue(threefold.board.is_repetition(2))
        line = "c6b5 b7a6 b5c6 a6b7"
        for suffix in ("", " c6b5"):
            result = tactics.read_search(output(line + suffix), threefold, depth(1))
            assert result.first
            self.assertEqual(result.first.past_threefold, bool(suffix))

    def test_incomplete_or_illegal(self) -> None:
        for text in ["", output("e2e4"), output("e2e4", "a1a8")]:
            with self.assertRaises(ValueError):
                tactics.read_search(text, case("e2e4"), depth(2))

    def test_a_mate_may_stop_before_the_requested_depth(self) -> None:
        text = output("e2e4").replace("score cp 0", "score mate 3")
        result = tactics.read_search(text, case("e2e4"), depth(5))
        self.assertEqual(result.iterations[-1].score, Score(kind="mate", value=3))

    def test_bad_suites_are_rejected(self) -> None:
        start = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq -"
        lines = {
            "no bm": f'{start} id "a";',
            "empty bm": f"{start} bm;",
            "no king": "8/8/8/8/8/8/8/K7 w - - bm Kb1;",
            "another history": f'{start} bm e4; history "e2e4";',
            "repeated id": f'{start} bm e4; id "a";\n{start} bm d4; id "a";',
            "nothing": "# comment\n",
        }
        with tempfile.TemporaryDirectory() as tmp:
            for name, text in lines.items():
                suite = Path(tmp) / "suite.epd"
                suite.write_text(text)
                with self.subTest(name), self.assertRaises(ValueError):
                    tactics.load(str(suite))

    def test_gains_and_losses(self) -> None:
        def search(move: str) -> Search:
            return tactics.read_search(output(move), case("e2e4"), depth(1))

        def result(baseline: str, candidate: str) -> TacticalResult:
            return TacticalResult(
                position="position startpos",
                expected=["e2e4"],
                baseline=search(baseline),
                candidate=search(candidate),
            )

        results = {
            "loss": result("e2e4", "d2d4"),
            "gain": result("d2d4", "e2e4"),
            "both": result("e2e4", "e2e4"),
        }
        summary = tactics.summarize(results, depth(1))
        self.assertEqual(summary.gains, ["gain"])
        self.assertEqual(summary.regressions, ["loss"])
        self.assertEqual(summary.common_solves, 1)
        self.assertEqual((summary.solved.baseline, summary.solved.candidate), (2, 2))
        self.assertEqual(summary.to_stable.baseline.nodes, 100)

    def test_compare_asks_both_engines(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            for side, move in (("baseline", "d2d4"), ("candidate", "e2e4")):
                engine = directory / side
                script = f"cat > {engine}.input\ncat <<END\n{output(move)}\nEND\n"
                engine.write_text(f"#!/bin/sh\n{script}")
                engine.chmod(0o755)
            limit = Limit(kind="movetime", value=200)
            summary = tactics.compare(directory, [case("e2e4")], limit)
            sent = (directory / "candidate.input").read_text()
            saved = (directory / "tactics.json").read_bytes()
        self.assertEqual(summary.gains, ["start"])
        self.assertIn("go movetime 200\n", sent)
        report = TacticalReport.model_validate_json(saved)
        self.assertEqual(report.summary, summary)
        self.assertEqual(
            report.cases["start"].candidate.iterations[0].score,
            Score(kind="cp", value=0),
        )


if __name__ == "__main__":
    unittest.main()
