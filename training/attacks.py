from collections.abc import Callable, Iterable
from typing import Protocol, cast

import numpy as np
from numba import njit
from numpy.typing import NDArray

type Step = tuple[int, int]

DIRECTIONS = ((1, 0), (0, 1), (1, 1), (1, -1), (-1, 0), (0, -1), (-1, -1), (-1, 1))
ROOK_RAYS = (0, 1, 4, 5)
BISHOP_RAYS = (2, 3, 6, 7)
KNIGHT_JUMPS = ((2, 1), (1, 2), (-1, 2), (-2, 1), (-2, -1), (-1, -2), (1, -2), (2, -1))
WHITE_CAPTURES = ((1, -1), (1, 1))
BLACK_CAPTURES = ((-1, -1), (-1, 1))


class Integers[Index](Protocol):
    def __getitem__(self, index: Index, /) -> int: ...
    def __setitem__(self, index: Index | slice, value: int, /) -> None: ...


type Vector = Integers[int]
type Grid = Integers[tuple[int, int]]


def kernel[F: Callable[..., object]](function: F) -> F:
    return cast(F, njit(function, nogil=True))


def reach(square: int, steps: Iterable[Step], distance: int) -> int:
    bits = 0
    for up, right in steps:
        for count in range(1, distance + 1):
            rank, file = square // 8 + count * up, square % 8 + count * right
            if 0 <= rank < 8 and 0 <= file < 8:
                bits |= 1 << (8 * rank + file)
    return bits


def table(steps: Iterable[Step], distance: int = 1) -> NDArray[np.int64]:
    bits = [reach(square, steps, distance) for square in range(64)]
    return np.array(bits, dtype=np.uint64).view(np.int64)


KNIGHT_ATTACKS: Vector = table(KNIGHT_JUMPS)
KING_ATTACKS: Vector = table(DIRECTIONS)
PAWN_ATTACKS: Grid = np.stack([table(WHITE_CAPTURES), table(BLACK_CAPTURES)])
RAYS: Grid = np.stack([table((step,), distance=7) for step in DIRECTIONS])


@kernel
def popcount(bits: int) -> int:
    bits -= (bits >> 1) & 0x5555555555555555
    bits = (bits & 0x3333333333333333) + ((bits >> 2) & 0x3333333333333333)
    bits = (bits + (bits >> 4)) & 0x0F0F0F0F0F0F0F0F
    return (bits * 0x0101010101010101) >> 56


@kernel
def bit_length(bits: int) -> int:
    for shift in (1, 2, 4, 8, 16, 32):
        bits |= bits >> shift
    return popcount(bits)


@kernel
def first_square(bits: int) -> int:
    return popcount(~bits & (bits - 1))


@kernel
def nth_square(bits: int, n: int) -> int:
    for _ in range(n):
        bits &= bits - 1
    return first_square(bits)


@kernel
def slide(directions: tuple[int, ...], square: int, occupied: int) -> int:
    attacks = 0
    for direction in directions:
        ray = RAYS[direction, square]
        blockers = ray & occupied
        if blockers:
            ascending = direction < 4
            blocker = first_square(blockers) if ascending else bit_length(blockers) - 1
            ray ^= RAYS[direction, blocker]
        attacks |= ray
    return attacks


@kernel
def rook_attacks(square: int, occupied: int) -> int:
    return slide(ROOK_RAYS, square, occupied)


@kernel
def bishop_attacks(square: int, occupied: int) -> int:
    return slide(BISHOP_RAYS, square, occupied)
