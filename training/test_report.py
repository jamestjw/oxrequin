import unittest
from unittest.mock import Mock

import numpy as np
from report import evaluate, fit_scale, interval


class ReportTest(unittest.TestCase):
    def test_only_training_labels_determine_calibration(self):
        rows = [
            {"split": "train", "classical_cp": -50, "cp": -100},
            {"split": "validation", "classical_cp": 50, "cp": 150},
            {"split": "test", "classical_cp": 50, "cp": 150},
        ]
        self.assertEqual(fit_scale(rows), 2)

    def test_paired_games_are_resampled_together(self):
        self.assertEqual(interval(["a", "a", "b", "b"], [1, -1, 2, -2]), [0, 0])

    def test_strict_improvement_required(self):
        network = Mock()
        rows = [
            {
                "fen": f"4k3/pp2pppp/2p5/3p4/3P4/2P5/PP2PPPP/4K2R {side} - - 0 1",
                "game": side,
                "cp": score,
                "classical_cp": 0,
            }
            for side, score in [("w", 600), ("b", -600)]
        ]
        network.predict.return_value = np.array([600, -600])
        result = evaluate(rows, network, 1)
        self.assertTrue(result["passed"])
        self.assertEqual(result["groups"]["black"]["integer"], 0)
        self.assertFalse(evaluate(rows, network, 1, reference=network)["passed"])
        reference = Mock()
        reference.predict.return_value = np.zeros(2)
        self.assertTrue(evaluate(rows, network, 1, reference=reference)["passed"])
        for row in rows:
            row["classical_cp"] = row["cp"] / 2
        self.assertFalse(evaluate(rows, network, 2, reference=reference)["passed"])
        network.predict.return_value = np.zeros(2)
        self.assertFalse(evaluate(rows, network, 1)["passed"])
