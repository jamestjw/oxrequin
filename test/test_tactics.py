import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import chess

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bin"))
import tactics


def search(*moves):
    lines = [
        f"info depth {i} score cp 0 nodes {100 * i} nps 10000 pv {move}"
        for i, move in enumerate(moves, 1)
    ]
    return "\n".join([*lines, f"bestmove {moves[-1].split()[0]}"])


class TacticsTest(unittest.TestCase):
    def test_first_and_stable(self):
        text = search("e2e4", "d2d4", "e2e4", "e2e4")
        result = tactics.parse(text, chess.Board(), ["e2e4"], 4)
        self.assertEqual(result["first"]["depth"], 1)
        self.assertEqual(result["stable"]["depth"], 3)
        self.assertEqual(result["stable"]["cpu_ms"], 30)
        self.assertIsNone(result["max_seldepth"])
        missed = tactics.parse(text, chess.Board(), ["d2d4"], None)
        self.assertIsNone(missed["stable"])
        self.assertFalse(missed["solved"])

    def test_full_history(self):
        cases = tactics.load("all")
        self.assertCountEqual(cases["promotion-mate"][1], ["f7f8q", "f7f8r"])
        board, expected = cases["threefold"]
        self.assertEqual(board.ply(), 36)
        self.assertTrue(board.is_repetition(2))
        line = "c6b5 b7a6 b5c6 a6b7"
        for suffix in ("", " c6b5"):
            result = tactics.parse(search(line + suffix), board, expected, 1)
            self.assertEqual(result["first"]["past_threefold"], bool(suffix))

    def test_incomplete_or_illegal(self):
        for text in ["", search("e2e4"), search("e2e4", "a1a8")]:
            with self.assertRaises(ValueError):
                tactics.parse(text, chess.Board(), ["e2e4"], 2)

    def test_gains_and_losses(self):
        cases = {k: (chess.Board(), ["e2e4"]) for k in ("a", "b")}
        hit, miss = search("e2e4"), search("d2d4")
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(
                tactics.subprocess, "check_output", side_effect=[hit, miss, miss, hit]
            ) as run,
        ):
            summary = tactics.compare(Path(tmp), cases, None, 200)
            self.assertIn("go movetime 200", run.call_args.kwargs["input"])
            self.assertEqual(summary["gains"], ["b"])
            self.assertEqual(summary["regressions"], ["a"])
            self.assertEqual(summary["common_solves"], 0)
