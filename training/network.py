import struct
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, NamedTuple

import chess
import numpy as np
from numpy.typing import ArrayLike, DTypeLike, NDArray

if TYPE_CHECKING:
    from torch import Tensor

INPUTS = 768
WIDTH = 128
WIDTHS = (128, 256, 512)
CENTIPAWN_SCALE = 200
MAX_ACCUMULATOR_SCALE = 8192
OUTPUT_SCALE = 4096
HEADER = struct.Struct("<8s5I")
CRELU = b"OXNNUE01"
SCRELU = b"OXNNUE02"
PHASED = b"OXNNUE03"
INTERPOLATED = b"OXNNUE04"
BUCKETS = 8
PIECE_COUNTS = 27
OUTPUT_COUNTS = {CRELU: 1, SCRELU: 1, PHASED: BUCKETS, INTERPOLATED: PIECE_COUNTS}


class Header(NamedTuple):
    magic: bytes
    inputs: int
    width: int
    accumulator_scale: int
    output_scale: int
    centipawn_scale: int


def phase[T: (int, NDArray[np.int64], Tensor)](pieces: T, buckets: int = BUCKETS) -> T:
    return (pieces - 6) * buckets // PIECE_COUNTS


def features(fen: str) -> list[int]:
    board = chess.Board(fen)
    if not board.turn:
        board = board.mirror()
    return [
        (piece.piece_type - 1 + 6 * (not piece.color)) * 64 + square
        for square, piece in board.piece_map().items()
    ]


def reverse[T: (NDArray[np.int32], NDArray[np.int64], Tensor)](indices: T) -> T:
    return ((indices + INPUTS // 2) % INPUTS) ^ 56


def quantize(values: ArrayLike, scale: int, dtype: DTypeLike) -> NDArray[np.integer]:
    rounded = np.rint(np.asarray(values, dtype=np.float64) * scale)
    limits = np.iinfo(dtype)
    if not np.all((rounded >= limits.min) & (rounded <= limits.max)):
        raise ValueError("weight outside integer range")
    return rounded.astype(dtype)


def accumulator_bound(
    weights: NDArray[np.integer], hidden_bias: NDArray[np.integer]
) -> int:
    magnitudes = np.abs(weights.astype(np.int32))
    largest = np.partition(magnitudes, -32, axis=0)[-32:]
    return int((np.abs(hidden_bias.astype(np.int32)) + largest.sum(axis=0)).max())


def serialize(
    magic: bytes,
    accumulator_scale: int,
    weights: NDArray[np.integer],
    hidden_bias: NDArray[np.integer],
    output_weights: NDArray[np.integer],
    output_bias: NDArray[np.integer],
) -> bytes:
    header = Header(
        magic=magic,
        inputs=INPUTS,
        width=len(hidden_bias),
        accumulator_scale=accumulator_scale,
        output_scale=OUTPUT_SCALE,
        centipawn_scale=CENTIPAWN_SCALE,
    )
    arrays = (weights, hidden_bias, output_weights, output_bias)
    return HEADER.pack(*header) + b"".join(array.tobytes() for array in arrays)


def export(
    path: Path,
    weights: NDArray[np.floating],
    hidden_bias: NDArray[np.floating],
    output_weights: NDArray[np.floating],
    output_bias: ArrayLike,
    *,
    squared: bool = False,
    phased: bool = False,
) -> None:
    width = len(hidden_bias)
    count = BUCKETS if phased else 1
    if (
        width not in WIDTHS
        or (phased and not squared)
        or np.shape(hidden_bias) != (width,)
        or np.shape(weights) != (INPUTS, width)
        or np.size(output_weights) != count * 2 * width
        or (phased and np.shape(output_weights) != (count, 2 * width))
        or np.size(output_bias) != count
    ):
        raise ValueError("wrong NNUE dimensions")
    accumulator_scale = MAX_ACCUMULATOR_SCALE
    while accumulator_scale:
        try:
            rows = quantize(weights, accumulator_scale, "<i2")
            quantized_bias = quantize(hidden_bias, accumulator_scale, "<i2")
        except ValueError:
            if not squared:
                raise
            accumulator_scale //= 2
            continue
        if not squared or accumulator_bound(rows, quantized_bias) <= 32767:
            break
        accumulator_scale //= 2
    else:
        raise ValueError("no safe accumulator scale")
    magic = PHASED if phased else SCRELU if squared else CRELU
    path.write_bytes(
        serialize(
            magic,
            accumulator_scale,
            rows,
            quantized_bias,
            quantize(output_weights, OUTPUT_SCALE, "<i2"),
            quantize(output_bias, accumulator_scale * OUTPUT_SCALE, "<i4"),
        )
    )


def centipawns(
    raw: NDArray[np.int64], divisor: int = MAX_ACCUMULATOR_SCALE * OUTPUT_SCALE
) -> NDArray[np.int64]:
    return np.sign(raw) * ((np.abs(raw) * CENTIPAWN_SCALE + divisor // 2) // divisor)


@dataclass(frozen=True, kw_only=True)
class Network:
    weights: NDArray[np.int16]
    hidden_bias: NDArray[np.int16]
    output_weights: NDArray[np.int64]
    output_bias: NDArray[np.int64]
    squared: bool
    accumulator_scale: int

    def predict(self, fens: Sequence[str]) -> NDArray[np.int64]:
        scores: list[np.int64] = []
        factor = self.accumulator_scale if self.squared else 1
        for fen in fens:
            us = np.array(features(fen), dtype=np.int32)
            indices = np.stack([us, reverse(us)])
            weights: NDArray[np.int32] = self.weights[indices].sum(
                axis=1, dtype=np.int32
            )
            sums = weights + self.hidden_bias
            active: NDArray[np.int32] = sums.clip(0, self.accumulator_scale).ravel()
            if self.squared:
                active = active**2
            count = len(self.output_bias)
            bucket = min(count - 1, max(0, phase(len(us), count)))
            scores.append(
                active @ self.output_weights[bucket] + self.output_bias[bucket] * factor
            )
        raw = np.asarray(scores, dtype=np.int64)
        return centipawns(raw, self.accumulator_scale * OUTPUT_SCALE * factor)


def read_header(data: bytes) -> Header:
    if len(data) < HEADER.size:
        raise ValueError("truncated NNUE header")
    header = Header._make(HEADER.unpack_from(data))
    if (
        header.magic not in OUTPUT_COUNTS
        or header.inputs != INPUTS
        or header.output_scale != OUTPUT_SCALE
        or header.centipawn_scale != CENTIPAWN_SCALE
    ):
        raise ValueError("unsupported NNUE header")
    scale = header.accumulator_scale
    if (
        not 0 < scale <= MAX_ACCUMULATOR_SCALE
        or scale & (scale - 1)
        or (header.magic == CRELU and scale != MAX_ACCUMULATOR_SCALE)
    ):
        raise ValueError("unsupported accumulator scale")
    return header


def load(path: Path) -> Network:
    data = path.read_bytes()
    header = read_header(data)
    width = header.width
    buckets = OUTPUT_COUNTS[header.magic]
    count = (INPUTS + 1 + 2 * buckets) * width
    length = HEADER.size + 2 * count + 4 * buckets
    if width not in WIDTHS or len(data) != length:
        raise ValueError("wrong NNUE format or size")
    rows = np.frombuffer(data, "<i2", offset=HEADER.size, count=count).reshape(
        -1, width
    )
    if header.magic != CRELU and accumulator_bound(rows[:INPUTS], rows[INPUTS]) > 32767:
        raise ValueError("unsafe SCReLU accumulator range")
    return Network(
        weights=rows[:INPUTS],
        hidden_bias=rows[INPUTS],
        output_weights=rows[INPUTS + 1 :].reshape(buckets, -1).astype(np.int64),
        output_bias=np.frombuffer(data, "<i4", offset=length - 4 * buckets).astype(
            np.int64
        ),
        squared=header.magic != CRELU,
        accumulator_scale=header.accumulator_scale,
    )


def interpolate(source: Path, destination: Path) -> None:
    network = load(source)
    if len(network.output_bias) != BUCKETS:
        raise ValueError("expected an eight-output OXNNUE03 network")
    sizes = np.arange(6, 6 + PIECE_COUNTS)
    centers = [sizes[phase(sizes) == i].mean() for i in range(BUCKETS)]
    index = np.interp(sizes, centers, np.arange(BUCKETS))
    left = np.floor(index).astype(int)
    right = np.ceil(index).astype(int)
    fraction = (index - left)[:, None]
    output_weights = (
        network.output_weights[left] * (1 - fraction)
        + network.output_weights[right] * fraction
    )
    output_bias = np.interp(sizes, centers, network.output_bias)
    with destination.open("xb") as dst:
        dst.write(
            serialize(
                INTERPOLATED,
                network.accumulator_scale,
                network.weights,
                network.hidden_bias,
                quantize(output_weights, 1, "<i2"),
                quantize(output_bias, 1, "<i4"),
            )
        )
