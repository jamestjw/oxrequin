import tempfile
import unittest
from pathlib import Path

import numpy as np
from export_test80 import Checkpoint, fit_multiplier
from network import BUCKETS, INPUTS, WIDTH, WIDTHS, load
from report import probability


class BulletExportTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.raw = Path(directory.name) / "raw.bin"
        self.net = self.raw.with_suffix(".nnue")
        self.rows = np.zeros((INPUTS + 1, WIDTH), dtype="<f4")
        self.output = np.zeros((2 * WIDTH, BUCKETS), dtype="<f4")
        self.bias = np.zeros(BUCKETS, dtype="<f4")

    def write(self):
        with self.raw.open("wb") as stream:
            for array in (self.rows, self.output, self.bias):
                array.tofile(stream)

    def test_supported_widths(self):
        for width in WIDTHS:
            with self.subTest(width=width):
                self.rows = np.zeros((INPUTS + 1, width), dtype="<f4")
                self.output = np.zeros((2 * width, BUCKETS), dtype="<f4")
                self.output[-1, -1] = 0.5
                self.write()
                model = Checkpoint.read(self.raw)
                self.assertEqual(model.weights.shape, (INPUTS, width))
                self.assertEqual(model.output[-1, -1], 0.5)

    def test_column_major_weights_and_scaled_bias(self):
        self.rows[3 * 64, 1] = 0.5
        self.rows[INPUTS, 1] = 0.5
        self.output[1, 0] = 0.5
        self.output[WIDTH + 1, 0] = -0.25
        self.bias[0] = 0.125
        self.write()
        model = Checkpoint.read(self.raw)
        fen = "4k3/pp6/8/8/8/8/P7/R3K3 w - - 0 1"
        self.assertEqual(model.predict(fen), 0.5625)
        model.write(self.net, 2.0)
        net = load(self.net)
        self.assertEqual(net.predict([fen]).item(), 225)
        self.assertEqual(net.output_bias[-1], 0)

    def test_malformed_checkpoint(self):
        self.bias[0] = np.nan
        self.write()
        with self.assertRaisesRegex(ValueError, "non-finite"):
            Checkpoint.read(self.raw)
        self.raw.write_bytes(self.raw.read_bytes()[:-1])
        with self.assertRaisesRegex(ValueError, "length"):
            Checkpoint.read(self.raw)

    def test_fit_validation_spread(self):
        scores = np.array([-300.0, -100.0, 25.0, 200.0])
        target = float(probability(scores * 1.5).std())
        self.assertAlmostEqual(fit_multiplier(scores, target), 1.5)
        with self.assertRaises(ValueError):
            fit_multiplier(np.zeros_like(scores), target)
