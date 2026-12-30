import numpy as np
from attacks import (
    KING_ATTACKS,
    KNIGHT_ATTACKS,
    PAWN_ATTACKS,
    bishop_attacks,
    first_square,
    popcount,
    rook_attacks,
)
from numba import njit

PAWN, KNIGHT, BISHOP, ROOK, QUEEN, KING = range(6)
WHITE, BLACK = range(2)
EMPTY = 12
NORMAL, PROMOTION, CASTLING, EN_PASSANT = range(4)
LAST_RANKS = 0xFF | -1 << 56

POSITION = np.dtype(
    [
        ("squares", np.int8, 64),
        ("kinds", np.int64, 6),
        ("colors", np.int64, 2),
        ("castling_rooks", np.int64),
        ("en_passant", np.int64),
        ("turn", np.int64),
    ],
    align=True,
)


@njit
def clear(position):
    position.squares[:] = EMPTY
    position.kinds[:] = 0
    position.colors[:] = 0
    position.castling_rooks = 0
    position.en_passant = 0
    position.turn = WHITE


@njit
def occupancy(position):
    return position.colors[WHITE] | position.colors[BLACK]


@njit
def toggle(position, square, piece):
    position.kinds[piece >> 1] ^= 1 << square
    position.colors[piece & 1] ^= 1 << square


@njit
def place(position, square, piece):
    if position.squares[square] != EMPTY:
        raise ValueError("occupied square")
    position.squares[square] = piece
    toggle(position, square, piece)


@njit
def remove(position, square):
    toggle(position, square, position.squares[square])
    position.squares[square] = EMPTY


@njit
def slider_attacks_king(position, occupied):
    ours, theirs = position.colors[position.turn], position.colors[1 - position.turn]
    king = first_square(position.kinds[KING] & ours)
    queens = position.kinds[QUEEN]
    return (
        rook_attacks(king, occupied) & (position.kinds[ROOK] | queens)
        | bishop_attacks(king, occupied) & (position.kinds[BISHOP] | queens)
    ) & theirs != 0


@njit
def in_check(position):
    ours, theirs = position.colors[position.turn], position.colors[1 - position.turn]
    king = first_square(position.kinds[KING] & ours)
    leapers = (
        KNIGHT_ATTACKS[king] & position.kinds[KNIGHT]
        | PAWN_ATTACKS[position.turn, king] & position.kinds[PAWN]
    )
    return leapers & theirs != 0 or slider_attacks_king(position, ours | theirs)


@njit
def can_capture_en_passant(position, target):
    occupied = occupancy(position)
    pawns = position.kinds[PAWN] & position.colors[position.turn]
    capturers = PAWN_ATTACKS[1 - position.turn, target] & pawns
    while capturers:
        capturer = capturers & -capturers
        after = occupied ^ capturer ^ (1 << (target ^ 8)) ^ (1 << target)
        if not slider_attacks_king(position, after):
            return True
        capturers ^= capturer
    return False


@njit
def pawn_targets(position, origin):
    turn = position.turn
    forward = 8 - 16 * turn
    capturable = position.colors[1 - turn] | position.en_passant
    targets = PAWN_ATTACKS[turn, origin] & capturable
    if position.squares[origin + forward] == EMPTY:
        targets |= 1 << (origin + forward)
        on_start_rank = origin // 8 == 1 + 5 * turn
        if on_start_rank and position.squares[origin + 2 * forward] == EMPTY:
            targets |= 1 << (origin + 2 * forward)
    return targets


@njit
def targets_from(position, origin):
    kind = position.squares[origin] >> 1
    if kind == PAWN:
        return pawn_targets(position, origin)
    occupied = occupancy(position)
    if kind == KNIGHT:
        attacks = KNIGHT_ATTACKS[origin]
    elif kind == BISHOP:
        attacks = bishop_attacks(origin, occupied)
    elif kind == ROOK:
        attacks = rook_attacks(origin, occupied)
    elif kind == QUEEN:
        attacks = rook_attacks(origin, occupied) | bishop_attacks(origin, occupied)
    else:
        attacks = KING_ATTACKS[origin]
    return attacks & ~position.colors[position.turn]


@njit
def move_type(position, origin, target):
    kind = position.squares[origin] >> 1
    if kind == KING and (position.colors[position.turn] >> target) & 1:
        return CASTLING
    if kind == PAWN and (position.en_passant >> target) & 1:
        return EN_PASSANT
    if kind == PAWN and target // 8 in (0, 7):
        return PROMOTION
    return NORMAL


@njit
def push(position, origin, target, promotion):
    kind = move_type(position, origin, target)
    piece, captured = position.squares[origin], position.squares[target]
    position.castling_rooks &= ~((1 << origin) | (1 << target))
    if piece >> 1 == KING:
        position.castling_rooks &= ~position.colors[position.turn]
    if captured >> 1 == KING:
        raise ValueError("captured king")

    remove(position, origin)
    if captured != EMPTY:
        remove(position, target)
    if kind == CASTLING:
        side = 1 if target > origin else -1
        place(position, origin + 2 * side, piece)
        place(position, origin + side, captured)
    elif kind == PROMOTION:
        place(position, target, 2 * promotion + position.turn)
    else:
        place(position, target, piece)
    if kind == EN_PASSANT:
        remove(position, target ^ 8)

    position.turn = 1 - position.turn
    position.en_passant = 0
    if piece >> 1 == PAWN and origin ^ target == 16:
        skipped = (origin + target) // 2
        if can_capture_en_passant(position, skipped):
            position.en_passant = 1 << skipped


@njit
def validate(position):
    kings = position.kinds[KING]
    for color in (WHITE, BLACK):
        ours = position.colors[color]
        if popcount(kings & ours) != 1:
            raise ValueError("expected one king of each color")
        at_home = first_square(kings & ours) == 56 * color + 4
        if position.castling_rooks & ours and not at_home:
            raise ValueError("castling rights without a king at home")
    if position.kinds[PAWN] & LAST_RANKS:
        raise ValueError("pawn on the first or last rank")
    if position.en_passant:
        skipped = first_square(position.en_passant)
        rank = 5 - 3 * position.turn
        if skipped // 8 != rank or position.squares[skipped] != EMPTY:
            raise ValueError("impossible en passant square")
