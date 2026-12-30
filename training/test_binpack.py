import random
import struct
import tempfile
import unittest
from collections import Counter
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from itertools import pairwise
from pathlib import Path

import chess
from binpack import Samples, chunk_index, decode, read_chunk, zobrist_key
from network import INPUTS, features

MOVE_TYPES = {"normal": 0, "promotion": 1, "castling": 2, "en passant": 3}


type Position = tuple[list[int], int]


@dataclass(frozen=True, kw_only=True)
class Entry:
    board: chess.Board
    move: chess.Move
    score: int


class Bits:
    def __init__(self) -> None:
        self.text = ""

    def append(self, value: int, size: int) -> None:
        width = (size - 1).bit_length()
        self.text += f"{value:0{width}b}" if width else ""

    def to_bytes(self) -> bytes:
        text = self.text + "0" * (-len(self.text) % 8)
        return bytes(int(text[i : i + 8], 2) for i in range(0, len(text), 8))


def zigzag(score: int) -> int:
    wrapped = (score + 32768) % 65536 - 32768
    return 2 * wrapped if wrapped >= 0 else -2 * wrapped - 1


def kind_of(board: chess.Board, move: chess.Move) -> str:
    if board.is_castling(move):
        return "castling"
    if board.is_en_passant(move):
        return "en passant"
    return "promotion" if move.promotion else "normal"


def rook_square(board: chess.Board, move: chess.Move) -> int:
    file = 7 if move.to_square > move.from_square else 0
    return move.from_square // 8 * 8 + file


def nibble(board: chess.Board, square: chess.Square) -> int:
    piece = board.piece_at(square)
    assert piece
    code = 2 * (piece.piece_type - 1) + (not piece.color)
    if board.castling_rights >> square & 1:
        return 13 if piece.color else 14
    if board.has_legal_en_passant() and square ^ 8 == board.ep_square:
        return 12
    return 15 if code == 11 and not board.turn else code


def encode_stem(entry: Entry, ply: int, moves: int) -> bytes:
    board, move = entry.board, entry.move
    nibbles = [nibble(board, square) for square in chess.SquareSet(board.occupied)]
    nibbles += [0] * (32 - len(nibbles))
    kind = kind_of(board, move)
    target = rook_square(board, move) if kind == "castling" else move.to_square
    promotion = move.promotion - chess.KNIGHT if move.promotion else 0
    packed = MOVE_TYPES[kind] << 14 | move.from_square << 8 | target << 2 | promotion
    return (
        struct.pack(">Q", board.occupied)
        + bytes(low | high << 4 for low, high in zip(nibbles[::2], nibbles[1::2]))
        + struct.pack(">5H", packed, zigzag(entry.score), ply, 0, moves)
    )


def encode_move(bits: Bits, board: chess.Board, move: chess.Move) -> None:
    ours = list(chess.SquareSet(board.occupied_co[board.turn]))
    bits.append(ours.index(move.from_square), len(ours))
    kind = board.piece_type_at(move.from_square)
    if kind == chess.PAWN:
        targets = {
            pseudo.to_square
            for pseudo in board.generate_pseudo_legal_moves(
                chess.BB_SQUARES[move.from_square]
            )
            if not board.is_en_passant(pseudo) or board.has_legal_en_passant()
        }
    else:
        targets = board.attacks(move.from_square)
        targets -= chess.SquareSet(board.occupied_co[board.turn])
    targets = sorted(targets)
    if move.promotion:
        index = 4 * targets.index(move.to_square) + move.promotion - chess.KNIGHT
        bits.append(index, 4 * len(targets))
        return
    rooks = chess.SquareSet(board.castling_rights & board.occupied_co[board.turn])
    rooks = list(rooks) if kind == chess.KING else []
    if board.is_castling(move):
        index = len(targets) + rooks.index(rook_square(board, move))
    else:
        index = targets.index(move.to_square)
    bits.append(index, len(targets) + len(rooks))


def encode_score(bits: Bits, delta: int) -> None:
    value = zigzag(delta)
    while value > 15:
        bits.append(value & 15 | 16, 32)
        value >>= 4
    bits.append(value, 32)


def encode_chain(entries: Sequence[Entry], ply: int) -> bytes:
    bits = Bits()
    for previous, entry in pairwise(entries):
        encode_move(bits, entry.board, entry.move)
        encode_score(bits, entry.score + previous.score)
    return encode_stem(entries[0], ply, len(entries) - 1) + bits.to_bytes()


def encode_file(chunks: Iterable[bytes]) -> bytes:
    return b"".join(struct.pack("<4sI", b"BINP", len(c)) + c for c in chunks)


def play(
    board: chess.Board, moves: Iterable[str], scores: Iterable[int]
) -> list[Entry]:
    entries: list[Entry] = []
    for text, score in zip(moves, scores, strict=True):
        move = chess.Move.from_uci(text)
        entries.append(Entry(board=board.copy(stack=False), move=move, score=score))
        board.push(move)
    return entries


def mirror(entries: Iterable[Entry]) -> list[Entry]:
    return [
        Entry(
            board=entry.board.mirror(),
            move=chess.Move(
                chess.square_mirror(entry.move.from_square),
                chess.square_mirror(entry.move.to_square),
            ),
            score=entry.score,
        )
        for entry in entries
    ]


def random_game(rng: random.Random, limit: int = 200) -> list[Entry]:
    board = chess.Board()
    entries: list[Entry] = []
    while len(entries) < limit and not board.is_game_over():
        moves = list(board.legal_moves)
        special = [move for move in moves if kind_of(board, move) != "normal"]
        move = rng.choice(special if special and rng.random() < 0.5 else moves)
        spread = rng.choice([20, 500, 12_000, 32_767])
        score = rng.randint(-spread - 1, spread)
        entries.append(Entry(board=board.copy(stack=False), move=move, score=score))
        board.push(move)
    return entries


def stem(fen: str, move: str) -> bytes:
    return encode_chain(play(chess.Board(fen), [move], [0]), 20)


def patch(data: bytes, offset: int, replacement: bytes) -> bytes:
    return data[:offset] + replacement + data[offset + len(replacement) :]


def is_quiet(entry: Entry, ply: int) -> bool:
    board, move = entry.board, entry.move
    return (
        ply >= 16
        and abs(entry.score) <= 10_000
        and chess.popcount(board.occupied) >= 6
        and not board.is_check()
        and not board.is_capture(move)
        and not move.promotion
    )


def expected(entries: Iterable[Entry], ply: int) -> list[Position]:
    return [
        (sorted(features(entry.board.fen())), entry.score)
        for ply, entry in enumerate(entries, ply)
        if is_quiet(entry, ply)
    ]


def decoded(samples: Samples) -> list[Position]:
    return [
        (sorted(row[row < INPUTS].tolist()), score)
        for row, score in zip(samples.pieces, samples.scores.tolist(), strict=True)
    ]


class BinpackTest(unittest.TestCase):
    def assert_round_trip(
        self, entries: Sequence[Entry], ply: int = 20
    ) -> list[Position]:
        rows = decoded(decode(encode_chain(entries, ply)))
        self.assertEqual(rows, expected(entries, ply))
        return rows

    def test_random_games_round_trip(self) -> None:
        rng = random.Random(126)
        seen: Counter[tuple[str, bool, int]] = Counter()
        chunk = b""
        rows: list[Position] = []
        for _ in range(60):
            game = random_game(rng)
            for entry in game:
                kind = kind_of(entry.board, entry.move)
                side = entry.move.to_square % 8 if kind == "castling" else 0
                seen[kind, entry.board.turn, side] += 1
            start = rng.randrange(len(game))
            for part, ply in ((game[:start], 0), (game[start:], start)):
                if part:
                    chunk += encode_chain(part, ply)
                    rows += expected(part, ply)
        for turn in chess.COLORS:
            for special in (
                ("castling", turn, 2),
                ("castling", turn, 6),
                ("en passant", turn, 0),
                ("promotion", turn, 0),
            ):
                self.assertGreater(seen[special], 2, special)
        samples = decode(chunk)
        self.assertGreater(len(rows), 1000)
        self.assertEqual(decoded(samples), rows)
        self.assertEqual(
            samples.keys.tolist(), [int(zobrist_key(pieces)) for pieces, _ in rows]
        )

    def test_en_passant_that_exposes_the_king_is_not_encoded(self) -> None:
        for fen in (
            "8/6pp/8/8/k2p3Q/8/4P2P/4K3 w - - 0 1",
            "8/6pp/8/8/R2p3k/8/4P2P/4K3 w - - 0 1",
        ):
            moves = ["e2e4", "d4d3", "h2h3", "h7h6"]
            entries = play(chess.Board(fen), moves, [1, 2, 3, 4])
            for name, chain in (("white", entries), ("black", mirror(entries))):
                with self.subTest(fen=fen, double_push=name):
                    self.assertEqual(len(self.assert_round_trip(chain)), 4)

    def test_legal_en_passant_from_the_stem_and_the_movetext(self) -> None:
        board = chess.Board("4k3/6pp/8/8/3p4/8/4P1P1/4K3 w - - 0 1")
        entries = play(board, ["e2e4", "d4e3", "g2g3", "h7h6"], [1, 2, 3, 4])
        self.assertEqual(
            [score for _, score in self.assert_round_trip(entries)], [1, 3, 4]
        )
        self.assert_round_trip(entries[1:])

    def test_stem_moves_of_every_kind(self) -> None:
        for fen, move in (
            ("r3k2r/p7/8/8/8/8/P7/R3K2R w KQkq - 0 1", "e1c1"),
            ("r3k2r/p7/8/8/8/8/P7/R3K2R b KQkq - 0 1", "e8g8"),
            ("4k3/P7/8/8/8/8/p6P/4K3 w - - 0 1", "a7a8n"),
        ):
            board = chess.Board(fen)
            after = board.copy()
            after.push_uci(move)
            reply = next(iter(after.legal_moves)).uci()
            with self.subTest(move=move):
                self.assert_round_trip(play(board, [move, reply], [5, 6]))

    def test_scores_wrap_around_16_bits(self) -> None:
        board = chess.Board()
        moves = ["g1f3", "g8f6", "f3g1", "f6g8", "b1c3"]
        scores = [32_000, 32_767, 5, -32_768, -7]
        rows = self.assert_round_trip(play(board, moves, scores))
        self.assertEqual([score for _, score in rows], [5, -7])

    def test_drop_early_and_extreme_positions(self) -> None:
        moves = ["g1f3", "g8f6", "f3g1", "f6g8"]
        entries = play(chess.Board(), moves, [10_000, 10_001, -10_000, -10_001])
        rows = self.assert_round_trip(entries, ply=16)
        self.assertEqual([score for _, score in rows], [10_000, -10_000])
        self.assertEqual(len(self.assert_round_trip(entries, ply=14)), 1)

    def test_malformed_chains(self) -> None:
        game = play(chess.Board(), ["e2e4", "e7e5", "g1f3"], [30, -30, 30])
        good = encode_chain(game, 20)
        rook = stem("4k3/8/8/8/8/8/8/R3K3 w - - 0 1", "e1e2")
        shifted_king = stem("4k3/8/8/8/8/8/8/R4K2 w - - 0 1", "f1f2")
        capture = Entry(
            board=chess.Board("4k3/8/8/8/8/8/8/4R1K1 w - - 0 1"),
            move=chess.Move.from_uci("e1e8"),
            score=0,
        )
        malformed = {
            "truncated stem": good[:20],
            "truncated movetext": good[:-2],
            "trailing bytes": good + bytes(3),
            "missing move": patch(good, 32, b"\x00\x09"),
            "33 pieces": patch(good, 2, b"\x01"),
            "too many kings": patch(good, 8, b"\xaa"),
            "no black king": stem("8/8/8/8/8/8/P7/4K3 w - - 0 1", "a2a3"),
            "pawn on the first rank": stem("4k3/8/8/8/8/8/8/P3K3 w - - 0 1", "e1e2"),
            "castling king off its square": patch(shifted_king, 8, b"\xad"),
            "castling rook off its square": patch(shifted_king, 8, b"\xda"),
            "empty origin": patch(rook, 24, b"\x14\x70"),
            "unreachable target": stem("4k3/8/8/8/8/8/8/R3K3 w - - 0 1", "e1e5"),
            "wrong move type": patch(rook, 24, b"\x84\x30"),
            "captured king": encode_chain([capture, capture], 20),
        }
        for chunk in (good, rook, shifted_king, encode_chain([capture], 20)):
            decode(chunk)
        for name, chunk in malformed.items():
            with self.subTest(name), self.assertRaises(ValueError):
                decode(chunk)

    def test_corrupted_bytes_never_escape_the_format(self) -> None:
        rng = random.Random(126)
        good = b"".join(encode_chain(random_game(rng), 0) for _ in range(5))
        rejected = 0
        for _ in range(2000):
            chunk = bytearray(good)
            for _ in range(rng.randint(1, 4)):
                chunk[rng.randrange(len(chunk))] = rng.randrange(256)
            try:
                samples = decode(bytes(chunk))
            except ValueError:
                rejected += 1
            else:
                self.assertTrue(((samples.pieces >= 0) & (samples.pieces <= 768)).all())
        self.assertGreater(rejected, 1000)


class ChunkIndexTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "test.binpack"

    def test_chunks_in_file_order(self) -> None:
        self.path.write_bytes(encode_file([b"abc", b"", b"defg"]))
        chunks = chunk_index(self.path)
        self.assertEqual(
            [read_chunk(self.path, chunk) for chunk in chunks], [b"abc", b"", b"defg"]
        )

    def test_malformed_files(self) -> None:
        good = encode_file([b"abc", b"defg"])
        for name, data in {
            "magic": good.replace(b"BINP", b"BINQ"),
            "second magic": good[:11] + b"JUNK" + good[15:],
            "truncated header": good[:14],
            "truncated chunk": good[:-1],
            "oversized chunk": struct.pack("<4sI", b"BINP", 2**32 - 1) + b"abc",
        }.items():
            self.path.write_bytes(data)
            with self.subTest(name), self.assertRaises(ValueError):
                chunk_index(self.path)
