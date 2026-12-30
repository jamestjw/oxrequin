import tempfile
import unittest
from pathlib import Path

import chess
import numpy as np
import torch
from interpolate import interpolate
from model import Model, dense, loss
from network import (
    CENTIPAWN_SCALE,
    INPUTS,
    MAX_ACCUMULATOR_SCALE,
    OUTPUT_SCALE,
    WIDTH,
    accumulator_bound,
    centipawns,
    export,
    features,
    load,
    reverse,
)
from train import Target, encode, mirror_mask, placement, reflect_files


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

    def test_dense_piece_lists_match_encoded_positions(self):
        board = chess.Board()
        rows: list[Target] = [{"fen": board.fen(), "cp": 0}]
        for turn in (chess.WHITE, chess.BLACK):
            board = chess.Board("4k3/8/8/3q4/8/8/8/R3K3 w - - 0 1")
            board.turn = turn
            rows.append({"fen": board.fen(), "cp": 0})
        pieces = torch.full((len(rows), 32), INPUTS, dtype=torch.int16)
        for row, target in zip(rows, pieces, strict=True):
            indices = torch.tensor(features(row["fen"]), dtype=torch.int16)
            target[: len(indices)] = indices
        self.assertTrue(torch.equal(dense(pieces), encode(rows)[0]))

    def test_file_reflection_preserves_both_perspectives_and_targets(self):
        board = chess.Board("4k3/8/8/8/3pP3/8/8/R3K3 b - e3 0 1")
        boards = [board, board.mirror(), chess.Board()]
        rows: list[Target] = [{"fen": b.fen(), "cp": 42} for b in boards]
        mask = mirror_mask(rows, ())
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
        rows: list[Target] = [
            {"fen": b.fen(), "cp": 0} for b in (board, board.mirror())
        ]
        board.castling_rights = 0
        rows.extend({"fen": b.fen(), "cp": 0} for b in (board, board.mirror()))
        self.assertEqual(mirror_mask(rows, ()).tolist(), [False, False, True, True])
        other = board.mirror().transform(chess.flip_horizontal)
        other.halfmove_clock = 17
        self.assertFalse(mirror_mask(rows, {placement(other.fen())}).any())

    def test_export_clips_after_summing_and_uses_both_perspectives(self):
        weights = np.zeros((INPUTS, WIDTH))
        weights[3 * 64, 0] = 2
        weights[5 * 64 + 4, 0] = -0.5
        output_weights = np.zeros(2 * WIDTH)
        output_weights[0], output_weights[WIDTH] = 1, -1
        export(self.path, weights, np.zeros(WIDTH), output_weights, [0.25])
        fens = [f"4k3/8/8/8/8/8/8/R3K3 {turn} - - 0 1" for turn in "wb"]
        self.assertEqual(load(self.path).predict(fens).tolist(), [250, -150])

    def test_symmetric_rounding_and_wide_output(self):
        divisor = MAX_ACCUMULATOR_SCALE * OUTPUT_SCALE
        raw = np.array([-divisor, -1, 0, 1, divisor], dtype=np.int64)
        self.assertEqual(
            centipawns(raw).tolist(), [-CENTIPAWN_SCALE, 0, 0, 0, CENTIPAWN_SCALE]
        )
        half = divisor // 16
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
            output_weights = np.zeros(2 * width)
            output_weights[:3] = 1
            output_weights[width : width + 3] = -1
            export(
                self.path,
                weights,
                np.zeros(width),
                output_weights,
                [0.125],
                squared=True,
            )
            fens = [f"4k3/8/8/8/8/8/8/R3K3 {turn} - - 0 1" for turn in "wb"]
            self.assertEqual(load(self.path).predict(fens).tolist(), [275, -225])

    def test_integer_screlu_tracks_float_scores(self):
        rows: list[Target] = [
            {"fen": fen, "cp": 0}
            for fen in (chess.STARTING_FEN, "4k3/8/8/8/8/8/3r4/4K3 b - - 0 1")
        ]
        torch.manual_seed(126)
        model = Model(256, squared=True)
        x, _ = encode(rows)
        scores = model(x).detach().numpy() * CENTIPAWN_SCALE
        model.save(self.path)
        actual = load(self.path).predict([row["fen"] for row in rows])
        np.testing.assert_allclose(scores, actual, atol=1)

    def test_phase_output_and_bias_match_for_all_piece_counts_and_turns(self):
        rows: list[Target] = []
        expected: list[int] = []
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
        np.testing.assert_array_equal(
            model(x).detach().numpy() * CENTIPAWN_SCALE, expected
        )
        model.save(self.path)
        network = load(self.path)
        np.testing.assert_array_equal(
            network.predict([r["fen"] for r in rows]), expected
        )
        self.path.write_bytes(self.path.read_bytes()[:-4])
        with self.assertRaises(ValueError):
            load(self.path)

    def test_interpolation_uses_bucket_centers_and_keeps_hidden_rows(self):
        model = Model(squared=True, phased=True)
        with torch.no_grad():
            model.output.weight.zero_()
            model.output.weight[:, 0] = torch.arange(8) * 7 / OUTPUT_SCALE
            model.output.weight[:, WIDTH] = -model.output.weight[:, 0]
            model.output.bias.copy_(torch.arange(8) / 8)
        model.save(self.path)
        before = load(self.path)
        dest = self.path.with_name("smooth.nnue")
        interpolate(self.path, dest)
        after = load(dest)
        np.testing.assert_array_equal(after.weights, before.weights)
        np.testing.assert_array_equal(after.hidden_bias, before.hidden_bias)
        self.assertEqual(before.accumulator_scale, after.accumulator_scale)
        self.assertEqual(after.output_weights.shape, (27, 2 * WIDTH))
        expected = [0, 0, *range(1, 24, 2), *range(26, 45, 2), 47, 49, 49]
        np.testing.assert_array_equal(after.output_weights[:, 0], expected)
        np.testing.assert_array_equal(
            after.output_weights[:, WIDTH], np.negative(expected)
        )
        self.assertEqual(after.output_bias[0], before.output_bias[0])
        self.assertEqual(after.output_bias[5], before.output_bias[1])
        self.assertEqual(after.output_bias[-1], before.output_bias[-1])
        self.assertEqual(
            after.output_bias[13],
            round((2 * before.output_bias[3] + before.output_bias[4]) / 3),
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
        output_weights = np.zeros(2 * WIDTH)
        output_weights[0] = 1
        export(
            self.path, weights, np.full(WIDTH, 1), output_weights, [0.5], squared=True
        )
        network = load(self.path)
        self.assertEqual(network.accumulator_scale, 2048)
        self.assertEqual(
            accumulator_bound(network.weights, network.hidden_bias), 9 * 2048
        )
        self.assertEqual(network.predict([chess.STARTING_FEN])[0], 100)

    def test_large_screlu_weight_reduces_scale_or_fails(self):
        weights = np.zeros((INPUTS, WIDTH))
        weights[0, 0] = 4
        args = weights, np.zeros(WIDTH), np.zeros(2 * WIDTH), [0]
        export(self.path, *args, squared=True)
        self.assertEqual(load(self.path).accumulator_scale, 4096)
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
        rows: list[Target] = []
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
