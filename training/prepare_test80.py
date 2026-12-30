import argparse
from collections.abc import Iterator
from pathlib import Path
from typing import NamedTuple

import chess
import numpy as np
from binpack import chunk_index, decode, read_chunk
from network import INPUTS
from numpy.typing import NDArray
from pydantic import FiniteFloat, TypeAdapter
from records import Record, Sample, Split, read_rows, write_samples


class Options(Record):
    sample: Path
    binpack: Path
    directory: Path
    bots: Path | None


class BotPosition(NamedTuple):
    fen: str
    reference_cp: int
    pieces: int
    december_cp: FiniteFloat
    stockfish_static_cp: FiniteFloat


BOT_POSITIONS = TypeAdapter(list[BotPosition])
RESERVED_CHUNKS = 3
PIECES = [
    chess.Piece(piece_type, color)
    for color in chess.COLORS
    for piece_type in chess.PIECE_TYPES
]
VALUES = {
    chess.PAWN: 1,
    chess.KNIGHT: 3,
    chess.BISHOP: 3,
    chess.ROOK: 5,
    chess.QUEEN: 9,
}


def position(fen: str) -> chess.Board:
    if len(fen.split()) != 6 or any(c in fen for c in "\r\n\t"):
        raise ValueError(f"invalid FEN: {fen!r}")
    board = chess.Board(fen)
    if not board.is_valid():
        raise ValueError(f"invalid position: {fen}")
    return board


def winning_capture(board: chess.Board) -> bool:
    for move in board.generate_legal_captures():
        victim = board.piece_type_at(move.to_square) or chess.PAWN
        attacker = board.piece_type_at(move.from_square) or chess.KING
        if VALUES[victim] > VALUES.get(attacker, 99) or not board.is_attacked_by(
            not board.turn, move.to_square
        ):
            return True
    return False


def quiet(board: chess.Board) -> bool:
    if board.is_check() or winning_capture(board):
        return False
    passed = board.copy(stack=False)
    passed.push(chess.Move.null())
    return not winning_capture(passed)


def held_out(path: Path) -> dict[Split, list[Sample]]:
    samples: dict[Split, list[Sample]] = {"validation": [], "test": []}
    for row in read_rows(path):
        if row.split == "train":
            continue
        if not 6 <= chess.popcount(position(row.fen).occupied) <= 32:
            raise ValueError(f"unexpected piece count: {row.fen}")
        samples[row.split].append(Sample(fen=row.fen, score=row.cp))
    if not all(samples.values()):
        raise ValueError("expected both validation and test positions")
    return samples


def quiet_bot_positions(path: Path) -> Iterator[Sample]:
    for row in BOT_POSITIONS.validate_json(path.read_bytes(), strict=True):
        board = position(row.fen)
        if row.pieces != chess.popcount(board.occupied):
            raise ValueError(f"incorrect piece count: {row.fen}")
        if abs(row.reference_cp) <= 300 and 6 <= row.pieces <= 32 and quiet(board):
            yield Sample(fen=row.fen, score=row.reference_cp)


def white_to_move_fen(features: NDArray[np.int16]) -> str:
    board = chess.Board(None)
    present: list[int] = features[features < INPUTS].tolist()
    for feature in present:
        board.set_piece_at(feature % 64, PIECES[feature // 64])
    return board.fen()


def reserved_positions(binpack: Path) -> list[Sample]:
    chunks = chunk_index(binpack)[:RESERVED_CHUNKS]
    parts = [decode(read_chunk(binpack, chunk)) for chunk in chunks]
    pieces = np.concatenate([part.pieces for part in parts])
    scores = np.concatenate([part.scores for part in parts])
    keys = np.concatenate([part.keys for part in parts])
    _, first = np.unique(keys, return_index=True)
    order: list[int] = np.sort(first).tolist()
    return [
        Sample(fen=white_to_move_fen(pieces[row]), score=int(scores[row]))
        for row in order
    ]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("sample", type=Path, help="December JSONL labels")
    parser.add_argument("binpack", type=Path)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--bots", type=Path, help="bot evaluation sample in JSON")
    options = Options.model_validate(vars(parser.parse_args()))
    options.directory.mkdir(parents=True, exist_ok=True)
    for split, samples in held_out(options.sample).items():
        write_samples(options.directory / f"{split}.tsv", samples)
    bots = quiet_bot_positions(options.bots) if options.bots else ()
    write_samples(options.directory / "bots.tsv", bots)
    reserved = reserved_positions(options.binpack)
    write_samples(options.directory / "engine.tsv", reserved)
    print(f"Reserved {len(reserved)} positions")


if __name__ == "__main__":
    main()
