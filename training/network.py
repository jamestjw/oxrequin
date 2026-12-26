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
PHASED = b"OXNNUE03"
INTERPOLATED = b"OXNNUE04"
BUCKETS = 8
PIECE_COUNTS = 27
OUTPUT_COUNTS = {CRELU: 1, SCRELU: 1, PHASED: BUCKETS, INTERPOLATED: PIECE_COUNTS}


def phase(pieces, buckets=BUCKETS):
    return (pieces - 6) * buckets // PIECE_COUNTS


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
    return rounded.astype(dtype)


def accumulator_bound(weights, bias):
    magnitudes = np.abs(weights.astype(np.int32))
    largest = np.partition(magnitudes, -32, axis=0)[-32:]
    return int((np.abs(bias.astype(np.int32)) + largest.sum(axis=0)).max())


def export(path, weights, bias, output, offset, *, squared=False, phased=False):
    width = len(bias)
    count = BUCKETS if phased else 1
    if (
        width not in WIDTHS
        or (phased and not squared)
        or np.shape(bias) != (width,)
        or np.shape(weights) != (INPUTS, width)
        or np.size(output) != count * 2 * width
        or (phased and np.shape(output) != (count, 2 * width))
        or np.size(offset) != count
    ):
        raise ValueError("wrong NNUE dimensions")
    scale = FT
    while scale:
        try:
            rows = quantize(weights, scale, "<i2")
            hidden = quantize(bias, scale, "<i2")
        except ValueError:
            if not squared:
                raise
            scale //= 2
            continue
        if not squared or accumulator_bound(rows, hidden) <= 32767:
            break
        scale //= 2
    else:
        raise ValueError("no safe accumulator scale")
    magic = PHASED if phased else SCRELU if squared else CRELU
    data = (
        HEADER.pack(magic, INPUTS, width, scale, OUT, SCALE)
        + rows.tobytes()
        + hidden.tobytes()
        + quantize(output, OUT, "<i2").tobytes()
        + quantize(offset, scale * OUT, "<i4").tobytes()
    )
    path.write_bytes(data)


def centipawns(raw, divisor=FT * OUT):
    return np.sign(raw) * ((np.abs(raw) * SCALE + divisor // 2) // divisor)


@dataclass(frozen=True)
class Network:
    weights: np.ndarray
    bias: np.ndarray
    output: np.ndarray
    offset: np.ndarray
    squared: bool
    scale: int

    def predict(self, fens):
        scores = []
        factor = self.scale if self.squared else 1
        for fen in fens:
            us = np.array(features(fen), dtype=np.int32)
            indices = np.stack([us, reverse(us)])
            sums = self.weights[indices].sum(axis=1, dtype=np.int32) + self.bias
            active = sums.clip(0, self.scale).ravel()
            if self.squared:
                active = active**2
            count = len(self.offset)
            bucket = min(count - 1, max(0, phase(len(us), count)))
            scores.append(active @ self.output[bucket] + self.offset[bucket] * factor)
        raw = np.asarray(scores, dtype=np.int64)
        return centipawns(raw, self.scale * OUT * factor)


def load(path):
    data = path.read_bytes()
    if len(data) < HEADER.size:
        raise ValueError("truncated NNUE header")
    magic, inputs, width, ft, out, scale = HEADER.unpack_from(data)
    if magic not in OUTPUT_COUNTS or (inputs, out, scale) != (
        INPUTS,
        OUT,
        SCALE,
    ):
        raise ValueError("unsupported NNUE header")
    if not 0 < ft <= FT or ft & (ft - 1) or (magic == CRELU and ft != FT):
        raise ValueError("unsupported accumulator scale")
    buckets = OUTPUT_COUNTS[magic]
    count = (INPUTS + 1 + 2 * buckets) * width
    length = HEADER.size + 2 * count + 4 * buckets
    if width not in WIDTHS or len(data) != length:
        raise ValueError("wrong NNUE format or size")
    rows = np.frombuffer(data, "<i2", offset=HEADER.size, count=count).reshape(
        -1, width
    )
    if magic != CRELU and accumulator_bound(rows[:INPUTS], rows[INPUTS]) > 32767:
        raise ValueError("unsafe SCReLU accumulator range")
    return Network(
        weights=rows[:INPUTS],
        bias=rows[INPUTS],
        output=rows[INPUTS + 1 :].reshape(buckets, -1).astype(np.int64),
        offset=np.frombuffer(data, "<i4", offset=length - 4 * buckets).astype(np.int64),
        squared=magic != CRELU,
        scale=ft,
    )
