import tempfile
import unittest
from pathlib import Path

import chess
import numpy as np
import torch
from interpolate import interpolate
from network import (
    FT,
    INPUTS,
    OUT,
    SCALE,
    WIDTH,
    accumulator_bound,
    centipawns,
    export,
    features,
    load,
    reverse,
)
from train import Model, encode, loss, mirror_mask, placement, reflect_files


class NetworkTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "test.nnue"

    def test_a1_and_black_perspective(self):
        board = chess.Board("4k3/8/8/8/8/8/8/R3K3 w - - 0 1")
        ids = sorted(features(board.fen()))
        self.assertEqual(ids, [3 * 64, 5 * 64 + 4, 11 * 64 + 60])
        self.assertEqual(sorted(features(board.mirror().fen())), ids)
        board.turn = chess.BLACK
        self.assertEqual(sorted(reverse(np.array(ids))), sorted(features(board.fen())))
        self.assertIn(9 * 64 + 56, features(board.fen()))

    def test_file_reflection_preserves_both_perspectives_and_targets(self):
        board = chess.Board("4k3/8/8/8/3pP3/8/8/R3K3 b - e3 0 1")
        boards = [board, board.mirror(), chess.Board()]
        rows = [{"fen": b.fen(), "cp": 42} for b in boards]
        mask = mirror_mask(rows, set())
        self.assertEqual(mask.tolist(), [True, True, False])
        x, y = encode(rows)
        reflected, targets = encode(
            [
                {
                    "fen": b.transform(chess.flip_horizontal).fen()
                    if i < 2
                    else b.fen(),
                    "cp": 42,
                }
                for i, b in enumerate(boards)
            ]
        )
        self.assertTrue(torch.equal(reflect_files(x, mask), reflected))
        self.assertTrue(torch.equal(y, targets))
        self.assertTrue(torch.equal(reflect_files(reflected, mask), x))

    def test_mirror_excludes_castling_and_normalized_held_out_inputs(self):
        board = chess.Board("4k3/8/2p5/8/8/8/8/R3K3 w Q - 0 1")
        rows = [{"fen": board.fen()}, {"fen": board.mirror().fen()}]
        board.castling_rights = 0
        rows.extend([{"fen": board.fen()}, {"fen": board.mirror().fen()}])
        self.assertEqual(mirror_mask(rows, set()).tolist(), [False, False, True, True])
        other = board.mirror().transform(chess.flip_horizontal)
        other.halfmove_clock = 17
        self.assertFalse(mirror_mask(rows, {placement(other.fen())}).any())

    def test_export_clips_after_summing_and_uses_both_perspectives(self):
        weights = np.zeros((INPUTS, WIDTH))
        weights[3 * 64, 0] = 2
        weights[5 * 64 + 4, 0] = -0.5
        output = np.zeros(2 * WIDTH)
        output[0], output[WIDTH] = 1, -1
        export(self.path, weights, np.zeros(WIDTH), output, [0.25])
        fens = [f"4k3/8/8/8/8/8/8/R3K3 {turn} - - 0 1" for turn in "wb"]
        self.assertEqual(load(self.path).predict(fens).tolist(), [250, -150])

    def test_symmetric_rounding_and_wide_output(self):
        raw = np.array([-FT * OUT, -1, 0, 1, FT * OUT], dtype=np.int64)
        self.assertEqual(centipawns(raw).tolist(), [-SCALE, 0, 0, 0, SCALE])
        half = FT * OUT // 16
        self.assertEqual(centipawns(np.array([-half, half])).tolist(), [-13, 13])
        export(
            self.path,
            np.zeros((INPUTS, WIDTH)),
            np.ones(WIDTH),
            np.full(2 * WIDTH, 4),
            [0],
        )
        self.assertEqual(load(self.path).predict([chess.STARTING_FEN])[0], 204800)

    def test_square_after_clipping_and_preserve_output_bias(self):
        for width in (128, 256, 512):
            weights = np.zeros((INPUTS, width))
            weights[3 * 64, :3] = (0.5, -0.25, 2)
            output = np.zeros(2 * width)
            output[:3] = 1
            output[width : width + 3] = -1
            export(self.path, weights, np.zeros(width), output, [0.125], squared=True)
            fens = [f"4k3/8/8/8/8/8/8/R3K3 {turn} - - 0 1" for turn in "wb"]
            self.assertEqual(load(self.path).predict(fens).tolist(), [275, -225])

    def test_integer_screlu_tracks_float_scores(self):
        rows = [
            {"fen": fen, "cp": 0}
            for fen in (chess.STARTING_FEN, "4k3/8/8/8/8/8/3r4/4K3 b - - 0 1")
        ]
        torch.manual_seed(126)
        model = Model(256, squared=True)
        x, _ = encode(rows)
        scores = model(x).detach().numpy() * SCALE
        model.save(self.path)
        actual = load(self.path).predict([row["fen"] for row in rows])
        np.testing.assert_allclose(scores, actual, atol=1)

    def test_phase_output_and_bias_match_for_all_piece_counts_and_turns(self):
        rows, expected = [], []
        board = chess.Board()
        for pieces in range(32, 1, -1):
            bucket = sum(pieces >= start for start in (10, 13, 17, 20, 23, 27, 30))
            for turn in (chess.WHITE, chess.BLACK):
                board.turn = turn
                rows.append({"fen": board.fen(), "cp": 0})
                expected.append(bucket * 25 - 50)
            if pieces > 2:
                board.remove_piece_at(chess.lsb(board.occupied & ~board.kings))
        x, _ = encode(rows)
        model = Model(squared=True, phased=True)
        with torch.no_grad():
            model.hidden.weight.zero_()
            model.hidden.bias.fill_(0.5)
            model.output.weight.zero_()
            model.output.weight[:, 0] = torch.arange(8) / 4
            model.output.bias.copy_(torch.arange(8) / 16 - 0.25)
        np.testing.assert_array_equal(model(x).detach().numpy() * SCALE, expected)
        model.save(self.path)
        net = load(self.path)
        np.testing.assert_array_equal(net.predict([r["fen"] for r in rows]), expected)
        self.path.write_bytes(self.path.read_bytes()[:-4])
        with self.assertRaises(ValueError):
            load(self.path)

    def test_interpolation_uses_bucket_centers_and_keeps_hidden_rows(self):
        model = Model(squared=True, phased=True)
        with torch.no_grad():
            model.output.weight.zero_()
            model.output.weight[:, 0] = torch.arange(8) * 7 / OUT
            model.output.weight[:, WIDTH] = -model.output.weight[:, 0]
            model.output.bias.copy_(torch.arange(8) / 8)
        model.save(self.path)
        before = load(self.path)
        dest = self.path.with_name("smooth.nnue")
        interpolate(self.path, dest)
        after = load(dest)
        np.testing.assert_array_equal(after.weights, before.weights)
        np.testing.assert_array_equal(after.bias, before.bias)
        self.assertEqual(before.scale, after.scale)
        self.assertEqual(after.output.shape, (27, 2 * WIDTH))
        expected = [0, 0, *range(1, 24, 2), *range(26, 45, 2), 47, 49, 49]
        np.testing.assert_array_equal(after.output[:, 0], expected)
        np.testing.assert_array_equal(after.output[:, WIDTH], np.negative(expected))
        self.assertEqual(after.offset[0], before.offset[0])
        self.assertEqual(after.offset[5], before.offset[1])
        self.assertEqual(after.offset[-1], before.offset[-1])
        self.assertEqual(
            after.offset[13], round((2 * before.offset[3] + before.offset[4]) / 3)
        )
        with self.assertRaises(FileExistsError):
            interpolate(self.path, dest)
        with self.assertRaises(ValueError):
            interpolate(dest, self.path)
        dest.write_bytes(dest.read_bytes()[:-4])
        with self.assertRaises(ValueError):
            load(dest)

    def test_export_leaves_room_for_all_pieces_and_bias(self):
        weights = np.full((INPUTS, WIDTH), -0.25)
        output = np.zeros(2 * WIDTH)
        output[0] = 1
        export(self.path, weights, np.full(WIDTH, 1), output, [0.5], squared=True)
        net = load(self.path)
        self.assertEqual(net.scale, 2048)
        self.assertEqual(accumulator_bound(net.weights, net.bias), 9 * 2048)
        self.assertEqual(net.predict([chess.STARTING_FEN])[0], 100)

    def test_large_screlu_weight_reduces_scale_or_fails(self):
        weights = np.zeros((INPUTS, WIDTH))
        weights[0, 0] = 4
        args = weights, np.zeros(WIDTH), np.zeros(2 * WIDTH), [0]
        export(self.path, *args, squared=True)
        self.assertEqual(load(self.path).scale, 4096)
        weights[0, 0] = 32768
        with self.assertRaisesRegex(ValueError, "no safe accumulator scale"):
            export(self.path, *args, squared=True)

    def test_reject_unsafe_screlu_file(self):
        weights = np.full((INPUTS, WIDTH), 0.25)
        export(self.path, weights, np.zeros(WIDTH), np.zeros(2 * WIDTH), [0])
        self.path.write_bytes(b"OXNNUE02" + self.path.read_bytes()[8:])
        with self.assertRaisesRegex(ValueError, "unsafe SCReLU"):
            load(self.path)

    def test_invalid_files_and_unrepresentable_weights_fail(self):
        for value in [4.0, np.nan]:
            with self.assertRaises(ValueError):
                export(
                    self.path,
                    np.full((INPUTS, WIDTH), value),
                    np.zeros(WIDTH),
                    np.zeros(2 * WIDTH),
                    [0],
                )
        self.path.write_bytes(b"OXNNUE01")
        with self.assertRaises(ValueError):
            load(self.path)

    def test_tiny_batch_overfits_and_survives_quantization(self):
        torch.set_num_threads(1)
        torch.manual_seed(126)
        board = chess.Board()
        rows = []
        for move, cp in zip(
            ["e2e4", "e7e5", "g1f3", "b8c6"], [100, -35, -125, 65], strict=True
        ):
            board.push_uci(move)
            rows.append({"fen": board.fen(), "cp": cp})
        x, y = encode(rows)
        model = Model()
        optimizer = torch.optim.AdamW(model.parameters(), lr=0.002)
        for _ in range(150):
            optimizer.zero_grad()
            loss(model, x, y).backward()
            optimizer.step()
        model.save(self.path)
        cp = load(self.path).predict([row["fen"] for row in rows])
        np.testing.assert_allclose(cp, [row["cp"] for row in rows], atol=2)
