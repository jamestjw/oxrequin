import struct
from dataclasses import dataclass

import chess
import numpy as np

INPUTS = 768
WIDTH = 128
SCALE = 200
FT = 8192
OUT = 4096
HEADER = struct.pack("<8s5I", b"OXNNUE01", INPUTS, WIDTH, FT, OUT, SCALE)


def features(fen):
    board = chess.Board(fen)
    if not board.turn:
        board = board.mirror()
    return [
        (piece.piece_type - 1 + 6 * (not piece.color)) * 64 + square
        for square, piece in board.piece_map().items()
    ]


def reverse(indices):
    return ((indices + INPUTS // 2) % INPUTS) ^ 56


def quantize(values, scale, dtype):
    rounded = np.rint(np.asarray(values, dtype=np.float64) * scale)
    limits = np.iinfo(dtype)
    if not np.all((rounded >= limits.min) & (rounded <= limits.max)):
        raise ValueError("weight outside integer range")
    return rounded.astype(dtype).tobytes()


def export(path, weights, bias, output, offset):
    data = (
        HEADER
        + quantize(weights, FT, "<i2")
        + quantize(bias, FT, "<i2")
        + quantize(output, OUT, "<i2")
        + quantize(offset, FT * OUT, "<i4")
    )
    path.write_bytes(data)


def centipawns(raw):
    divisor = FT * OUT
    return np.sign(raw) * ((np.abs(raw) * SCALE + divisor // 2) // divisor)


@dataclass(frozen=True)
class Network:
    weights: np.ndarray
    bias: np.ndarray
    output: np.ndarray
    offset: int

    def predict(self, fens):
        scores = []
        for fen in fens:
            us = np.array(features(fen), dtype=np.int32)
            indices = np.stack([us, reverse(us)])
            sums = self.weights[indices].sum(axis=1, dtype=np.int32) + self.bias
            active = sums.clip(0, FT).ravel()
            scores.append(active @ self.output + self.offset)
        return centipawns(np.asarray(scores, dtype=np.int64))


def load(path):
    data = path.read_bytes()
    length = len(HEADER) + 2 * (INPUTS + 3) * WIDTH + 4
    if len(data) != length or not data.startswith(HEADER):
        raise ValueError("wrong NNUE format or size")
    values = np.frombuffer(data, "<i2", offset=len(HEADER), count=(INPUTS + 3) * WIDTH)
    rows = values.reshape(INPUTS + 3, WIDTH)
    return Network(
        weights=rows[:INPUTS],
        bias=rows[INPUTS],
        output=rows[-2:].ravel().astype(np.int64),
        offset=struct.unpack_from("<i", data, length - 4)[0],
    )
