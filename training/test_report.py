import unittest
from collections.abc import Sequence
from dataclasses import dataclass, replace

import chess
import numpy as np
from numpy.typing import NDArray
from records import Row, Split
from report import evaluate, fit_scale, interval


@dataclass(frozen=True, kw_only=True)
class FixedScores:
    scores: list[int]

    def predict(self, fens: Sequence[str]) -> NDArray[np.int64]:
        return np.array(self.scores, dtype=np.int64)


def row(
    cp: int,
    classical_cp: float,
    *,
    split: Split = "test",
    game: str = "a",
    fen: str = chess.STARTING_FEN,
) -> Row:
    return Row(
        game=game,
        fen=fen,
        split=split,
        cp=cp,
        depth=1,
        nodes=1,
        bestmove="e2e4",
        classical_cp=classical_cp,
    )


class ReportTest(unittest.TestCase):
    def test_only_training_labels_determine_calibration(self) -> None:
        rows = [
            row(-100, -50, split="train"),
            row(150, 50, split="validation"),
            row(150, 50, split="test"),
        ]
        self.assertEqual(fit_scale(rows), 2)

    def test_paired_games_are_resampled_together(self) -> None:
        differences = np.array([1, -1, 2, -2], dtype=np.float64)
        self.assertEqual(interval(["a", "a", "b", "b"], differences), (0, 0))

    def test_strict_improvement_required(self) -> None:
        board = "4k3/pp2pppp/2p5/3p4/3P4/2P5/PP2PPPP/4K2R"
        rows = [
            row(score, 0, game=side, fen=f"{board} {side} - - 0 1")
            for side, score in [("w", 600), ("b", -600)]
        ]
        perfect = FixedScores(scores=[600, -600])
        useless = FixedScores(scores=[0, 0])
        result = evaluate(rows, perfect, 1)
        self.assertTrue(result.passed)
        self.assertEqual(result.groups["black"].integer, 0)
        self.assertIsNone(result.groups["black"].reference)
        self.assertFalse(evaluate(rows, perfect, 1, reference=perfect).passed)
        self.assertTrue(evaluate(rows, perfect, 1, reference=useless).passed)
        halved = [replace(row, classical_cp=row.cp / 2) for row in rows]
        self.assertFalse(evaluate(halved, perfect, 2, reference=useless).passed)
        self.assertFalse(evaluate(halved, useless, 1).passed)

    def test_wrong_number_of_predictions(self) -> None:
        with self.assertRaisesRegex(ValueError, "invalid predictions"):
            evaluate([row(1, 1)], FixedScores(scores=[1, 2]), 1)
