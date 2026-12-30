import tempfile
import unittest
from collections.abc import Iterable
from itertools import repeat
from pathlib import Path

import chess
import numpy as np
import torch
from binpack import Samples
from export_test80 import fit_multiplier, read_model, write
from model import Model, array, dense
from network import CENTIPAWN_SCALE, INPUTS, features, load
from numpy.typing import NDArray
from report import probability
from train_test80 import Settings, train


def padded(fens: Iterable[str]) -> NDArray[np.int16]:
    rows = [features(fen) for fen in fens]
    return np.array([row + [INPUTS] * (32 - len(row)) for row in rows], dtype=np.int16)


class TrainTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.checkpoint = Path(directory.name) / "model.pt"
        torch.set_num_threads(1)

    def test_fits_the_scores_and_keeps_weights_in_range(self) -> None:
        fens = [chess.STARTING_FEN, "4k3/8/8/8/8/8/PPPP4/4K3 b - - 0 1"] * 32
        scores = [200, -600] * 32
        pool = Samples(
            pieces=padded(fens),
            scores=np.array(scores, dtype=np.int16),
            keys=np.zeros(64, dtype=np.uint64),
        )
        settings = Settings(
            width=128,
            superbatches=3,
            batches=60,
            batch_size=16,
            weight_limit=0.5,
        )
        history = train(settings, repeat(pool), self.checkpoint, "cpu")
        self.assertEqual(len(history), 3)
        self.assertAlmostEqual(history[0].rate, settings.initial_rate)
        self.assertAlmostEqual(history[-1].rate, settings.final_rate)
        self.assertLess(history[-1].loss, 1e-5)
        model = read_model(self.checkpoint)
        for parameter in model.parameters():
            self.assertLessEqual(parameter.abs().max().item(), 0.5)
        with torch.no_grad():
            logits = model(dense(torch.from_numpy(pool.pieces[:2])))
        np.testing.assert_allclose(array(logits) * 400, scores[:2], atol=10)

    def test_pool_smaller_than_a_batch(self) -> None:
        pool = Samples(
            pieces=padded([chess.STARTING_FEN]),
            scores=np.zeros(1, dtype=np.int16),
            keys=np.zeros(1, dtype=np.uint64),
        )
        settings = Settings(width=128, superbatches=1, batches=1, batch_size=2)
        with self.assertRaises(ValueError):
            train(settings, repeat(pool), self.checkpoint, "cpu")


class ExportTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.checkpoint = Path(directory.name) / "model.pt"
        self.net = self.checkpoint.with_suffix(".nnue")

    def test_exported_scores_follow_the_checkpoint_and_the_multiplier(self) -> None:
        fens = [chess.STARTING_FEN, "4k3/pp6/8/8/8/8/P7/R3K3 b - - 0 1"]
        for width in (128, 512):
            torch.manual_seed(126)
            model = Model(width, squared=True, phased=True)
            with torch.no_grad():
                model.output.bias.add_(0.25)
                expected = array(model(dense(torch.from_numpy(padded(fens)))))
            torch.save(model.state_dict(), self.checkpoint)
            for multiplier in (1.0, 2.0):
                self.net.unlink(missing_ok=True)
                write(read_model(self.checkpoint), self.net, multiplier)
                with self.subTest(width=width, multiplier=multiplier):
                    np.testing.assert_allclose(
                        load(self.net).predict(fens),
                        expected * multiplier * CENTIPAWN_SCALE,
                        atol=2,
                    )

    def test_reject_impossible_multipliers(self) -> None:
        model = Model(squared=True, phased=True)
        for multiplier in (0.0, -1.0, float("nan"), float("inf")):
            with self.subTest(multiplier), self.assertRaises(ValueError):
                write(model, self.net, multiplier)

    def test_fit_validation_spread(self) -> None:
        scores = np.array([-300.0, -100.0, 25.0, 200.0])
        target = float(probability(scores * 1.5).std())
        self.assertAlmostEqual(fit_multiplier(scores, target), 1.5)
        with self.assertRaises(ValueError):
            fit_multiplier(np.zeros_like(scores), target)
