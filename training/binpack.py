import struct
from dataclasses import dataclass
from pathlib import Path
from typing import NamedTuple

import numpy as np
from attacks import Vector, bit_length, first_square, kernel, nth_square, popcount
from network import INPUTS
from numpy.typing import NDArray
from position import (
    BLACK,
    CASTLING,
    EMPTY,
    KING,
    KNIGHT,
    NORMAL,
    PAWN,
    POSITION,
    ROOK,
    Position,
    clear,
    in_check,
    move_type,
    occupancy,
    place,
    push,
    targets_from,
    validate,
)

HEADER = struct.Struct("<4sI")
MAX_CHUNK_BYTES = 100 << 20
STEM_BYTES = 34
SCORE_BITS = 4
MIN_MOVE_BITS = SCORE_BITS + 1
MAX_MOVE_BYTES = 8
DOUBLE_PUSHED_PAWN, WHITE_CASTLING_ROOK, BLACK_CASTLING_ROOK, BLACK_KING_TO_MOVE = (
    range(12, 16)
)
ZOBRIST = np.random.default_rng(126).integers(2**64, size=INPUTS, dtype=np.uint64)


class ChunkHeader(NamedTuple):
    magic: bytes
    size: int


@dataclass(frozen=True, kw_only=True)
class Chunk:
    offset: int
    size: int


@dataclass(frozen=True, kw_only=True)
class Samples:
    pieces: NDArray[np.int16]
    scores: NDArray[np.int16]
    keys: NDArray[np.uint64]


def zobrist_key(features: list[int]) -> np.uint64:
    return np.bitwise_xor.reduce(ZOBRIST[features])


@kernel
def read_big_endian(data: Vector, offset: int, size: int) -> int:
    value = 0
    for index in range(offset, offset + size):
        value = (value << 8) | data[index]
    return value


@kernel
def unzigzag(value: int) -> int:
    return (value >> 1) ^ -(value & 1)


@kernel
def read_position(data: Vector, offset: int, position: Position) -> None:
    clear(position)
    occupied = read_big_endian(data, offset, 8)
    if popcount(occupied) > 32:
        raise ValueError("more than 32 pieces")
    for index in range(popcount(occupied)):
        square = first_square(occupied)
        occupied &= occupied - 1
        piece = (data[offset + 8 + index // 2] >> (4 * (index % 2))) & 15
        if piece == DOUBLE_PUSHED_PAWN:
            position.en_passant = 1 << (square ^ 8)
            piece = 2 * PAWN + (square // 8 == 4)
        elif piece in (WHITE_CASTLING_ROOK, BLACK_CASTLING_ROOK):
            color = piece - WHITE_CASTLING_ROOK
            if square not in (56 * color, 56 * color + 7):
                raise ValueError("misplaced castling rook")
            position.castling_rooks |= 1 << square
            piece = 2 * ROOK + color
        elif piece == BLACK_KING_TO_MOVE:
            position.turn = BLACK
            piece = 2 * KING + BLACK
        place(position, square, piece)
    validate(position)


@kernel
def read_stem_move(
    data: Vector, offset: int, position: Position
) -> tuple[int, int, int]:
    packed = read_big_endian(data, offset, 2)
    origin, target = (packed >> 8) & 63, (packed >> 2) & 63
    if not (position.colors[position.turn] >> origin) & 1:
        raise ValueError("stem moves a missing piece")
    targets = targets_from(position, origin)
    if position.squares[origin] >> 1 == KING:
        targets |= position.castling_rooks & position.colors[position.turn]
    if not (targets >> target) & 1:
        raise ValueError("impossible stem move")
    if packed >> 14 != move_type(position, origin, target):
        raise ValueError("wrong stem move type")
    return origin, target, KNIGHT + (packed & 3)


@kernel
def read_bits(data: Vector, cursor: int, count: int) -> tuple[int, int]:
    window = (data[cursor >> 3] << 8) | data[(cursor >> 3) + 1]
    bits = window >> (16 - (cursor & 7) - count)
    return bits & ((1 << count) - 1), cursor + count


@kernel
def read_index(data: Vector, cursor: int, size: int) -> tuple[int, int]:
    if size == 0:
        raise ValueError("piece without moves")
    index, cursor = read_bits(data, cursor, bit_length(size - 1))
    if index >= size:
        raise ValueError("impossible move")
    return index, cursor


@kernel
def read_move(
    data: Vector, cursor: int, position: Position
) -> tuple[int, int, int, int]:
    ours = position.colors[position.turn]
    index, cursor = read_index(data, cursor, popcount(ours))
    origin = nth_square(ours, index)
    targets = targets_from(position, origin)
    count = popcount(targets)
    kind = position.squares[origin] >> 1
    if kind == PAWN and origin // 8 == 6 - 5 * position.turn:
        index, cursor = read_index(data, cursor, 4 * count)
        return origin, nth_square(targets, index // 4), KNIGHT + index % 4, cursor
    rooks = position.castling_rooks & ours if kind == KING else 0
    index, cursor = read_index(data, cursor, count + popcount(rooks))
    if index < count:
        return origin, nth_square(targets, index), PAWN, cursor
    return origin, nth_square(rooks, index - count), PAWN, cursor


@kernel
def read_score(data: Vector, cursor: int, previous: int) -> tuple[int, int]:
    value = 0
    for shift in range(0, 16, SCORE_BITS):
        block, cursor = read_bits(data, cursor, SCORE_BITS + 1)
        value |= (block & ((1 << SCORE_BITS) - 1)) << shift
        if not block >> SCORE_BITS:
            score = unzigzag(value) - previous
            return ((score + 32768) & 65535) - 32768, cursor
    raise ValueError("score outside 16 bits")


@kernel
def is_quiet(
    position: Position, origin: int, target: int, score: int, ply: int
) -> bool:
    kind = move_type(position, origin, target)
    return (
        ply >= 16
        and abs(score) <= 10_000
        and popcount(occupancy(position)) >= 6
        and (kind == CASTLING or (kind == NORMAL and position.squares[target] == EMPTY))
        and not in_check(position)
    )


@kernel
def write_features(position: Position, pieces: NDArray[np.int16]) -> np.uint64:
    occupied = occupancy(position)
    turn = position.turn
    key: np.uint64 = np.uint64(0)
    pieces[:] = INPUTS
    for slot in range(popcount(occupied)):
        square = first_square(occupied)
        occupied &= occupied - 1
        piece = position.squares[square]
        plane = (piece >> 1) + 6 * ((piece & 1) != turn)
        feature = 64 * plane + (square ^ (56 * turn))
        pieces[slot] = feature
        key ^= ZOBRIST[feature]
    return key


@kernel
def decode_chains(
    data: Vector,
    size: int,
    board: NDArray[np.void],
    pieces: NDArray[np.int16],
    scores: NDArray[np.int16],
    keys: NDArray[np.uint64],
) -> int:
    position: Position = board[0]
    offset = 0
    kept = 0
    while offset < size:
        if size - offset < STEM_BYTES:
            raise ValueError("truncated chain")
        read_position(data, offset, position)
        origin, target, promotion = read_stem_move(data, offset + 24, position)
        score = unzigzag(read_big_endian(data, offset + 26, 2))
        ply = read_big_endian(data, offset + 28, 2) & 0x3FFF
        moves = read_big_endian(data, offset + 32, 2)
        cursor = 8 * (offset + STEM_BYTES)
        for index in range(moves + 1):
            if index:
                push(position, origin, target, promotion)
                origin, target, promotion, cursor = read_move(data, cursor, position)
                score, cursor = read_score(data, cursor, score)
                if cursor > 8 * size:
                    raise ValueError("truncated movetext")
            if is_quiet(position, origin, target, score, ply + index):
                keys[kept] = write_features(position, pieces[kept])
                scores[kept] = score
                kept += 1
        offset = (cursor + 7) // 8
    return kept


def decode(chunk: bytes) -> Samples:
    capacity = 8 * len(chunk) // MIN_MOVE_BITS + 1
    pieces = np.empty((capacity, 32), dtype=np.int16)
    scores = np.empty(capacity, dtype=np.int16)
    keys = np.empty(capacity, dtype=np.uint64)
    padded = np.frombuffer(chunk + bytes(MAX_MOVE_BYTES), dtype=np.uint8)
    board = np.empty(1, dtype=POSITION)
    kept = decode_chains(padded, len(chunk), board, pieces, scores, keys)
    return Samples(pieces=pieces[:kept], scores=scores[:kept], keys=keys[:kept])


def chunk_index(path: Path) -> list[Chunk]:
    chunks: list[Chunk] = []
    offset, end = 0, path.stat().st_size
    with path.open("rb") as stream:
        while offset < end:
            stream.seek(offset)
            header = stream.read(HEADER.size)
            if len(header) < HEADER.size:
                raise ValueError("truncated chunk header")
            magic, size = ChunkHeader._make(HEADER.unpack(header))
            if magic != b"BINP":
                raise ValueError("wrong binpack magic")
            offset += HEADER.size
            if size > min(MAX_CHUNK_BYTES, end - offset):
                raise ValueError("impossible chunk size")
            chunks.append(Chunk(offset=offset, size=size))
            offset += size
    return chunks


def read_chunk(path: Path, chunk: Chunk) -> bytes:
    with path.open("rb") as stream:
        stream.seek(chunk.offset)
        return stream.read(chunk.size)
