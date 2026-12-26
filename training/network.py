import struct
from dataclasses import dataclass

import chess
import numpy as np

INPUTS = 768
WIDTH = 128
WIDTHS = (128, 256, 512)
SCALE = 200
FT = 8192
OUT = 4096
HEADER = struct.Struct("<8s5I")
CRELU = b"OXNNUE01"
SCRELU = b"OXNNUE02"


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


def export(path, weights, bias, output, offset, *, squared=False):
    width = len(bias)
    if (
        width not in WIDTHS
        or np.shape(weights) != (INPUTS, width)
        or np.size(output) != 2 * width
        or np.size(offset) != 1
    ):
        raise ValueError("wrong NNUE dimensions")
    data = (
        HEADER.pack(SCRELU if squared else CRELU, INPUTS, width, FT, OUT, SCALE)
        + quantize(weights, FT, "<i2")
        + quantize(bias, FT, "<i2")
        + quantize(output, OUT, "<i2")
        + quantize(offset, FT * OUT, "<i4")
    )
    path.write_bytes(data)


def centipawns(raw, divisor=FT * OUT):
    return np.sign(raw) * ((np.abs(raw) * SCALE + divisor // 2) // divisor)


@dataclass(frozen=True)
class Network:
    weights: np.ndarray
    bias: np.ndarray
    output: np.ndarray
    offset: int
    squared: bool

    def predict(self, fens):
        scores = []
        for fen in fens:
            us = np.array(features(fen), dtype=np.int32)
            indices = np.stack([us, reverse(us)])
            sums = self.weights[indices].sum(axis=1, dtype=np.int32) + self.bias
            active = sums.clip(0, FT).ravel()
            if self.squared:
                active = active**2
            scores.append(active @ self.output)
        factor = FT if self.squared else 1
        raw = np.asarray(scores, dtype=np.int64) + self.offset * factor
        return centipawns(raw, FT * OUT * factor)


def load(path):
    data = path.read_bytes()
    if len(data) < HEADER.size:
        raise ValueError("truncated NNUE header")
    magic, inputs, width, ft, out, scale = HEADER.unpack_from(data)
    if magic not in (CRELU, SCRELU) or (inputs, ft, out, scale) != (
        INPUTS,
        FT,
        OUT,
        SCALE,
    ):
        raise ValueError("unsupported NNUE header")
    length = HEADER.size + 2 * (INPUTS + 3) * width + 4
    if width not in WIDTHS or len(data) != length:
        raise ValueError("wrong NNUE format or size")
    values = np.frombuffer(data, "<i2", offset=HEADER.size, count=(INPUTS + 3) * width)
    rows = values.reshape(INPUTS + 3, width)
    return Network(
        weights=rows[:INPUTS],
        bias=rows[INPUTS],
        output=rows[-2:].ravel().astype(np.int64),
        offset=struct.unpack_from("<i", data, length - 4)[0],
        squared=magic == SCRELU,
    )
