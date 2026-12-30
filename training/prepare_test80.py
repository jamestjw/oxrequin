import argparse
from pathlib import Path
from typing import Literal

import chess
import numpy as np
from binpack import chunk_index, decode, read_chunk
from network import INPUTS
from numpy.typing import NDArray
from pydantic import BaseModel, ConfigDict, FiniteFloat, TypeAdapter


class Label(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")

    game: str
    fen: str
    split: Literal["train", "validation", "test"]
    cp: int
    depth: int
    nodes: int
    bestmove: str
    classical_cp: FiniteFloat


BotSample = TypeAdapter(list[tuple[str, int, int, FiniteFloat, FiniteFloat]])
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


def prepare(sample: Path, bots: Path | None, directory: Path) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    with (
        sample.open("rb") as stream,
        (directory / "validation.tsv").open("x") as validation,
        (directory / "test.tsv").open("x") as test,
    ):
        for line in stream:
            row = Label.model_validate_json(line)
            if row.split == "train":
                continue
            board = position(row.fen)
            if not 6 <= chess.popcount(board.occupied) <= 32:
                raise ValueError(f"unexpected piece count: {row.fen}")
            out = validation if row.split == "validation" else test
            print(row.fen, row.cp, sep="\t", file=out)
        if not validation.tell() or not test.tell():
            raise ValueError("expected both validation and test positions")

    with (directory / "bots.tsv").open("x") as out:
        if bots is None:
            return
        for fen, score, pieces, _, _ in BotSample.validate_json(
            bots.read_bytes(), strict=True
        ):
            board = position(fen)
            if pieces != chess.popcount(board.occupied):
                raise ValueError(f"incorrect piece count: {fen}")
            if abs(score) <= 300 and 6 <= pieces <= 32 and quiet(board):
                print(fen, score, sep="\t", file=out)


def white_to_move_fen(features: NDArray[np.int16]) -> str:
    board = chess.Board(None)
    present: list[int] = features[features < INPUTS].tolist()
    for feature in present:
        board.set_piece_at(feature % 64, PIECES[feature // 64])
    return board.fen()


def reserve(binpack: Path, directory: Path) -> None:
    chunks = chunk_index(binpack)[:RESERVED_CHUNKS]
    samples = [decode(read_chunk(binpack, chunk)) for chunk in chunks]
    pieces = np.concatenate([part.pieces for part in samples])
    scores = np.concatenate([part.scores for part in samples])
    keys = np.concatenate([part.keys for part in samples])
    _, first = np.unique(keys, return_index=True)
    with (directory / "engine.tsv").open("x") as out:
        for row in np.sort(first):
            print(white_to_move_fen(pieces[row]), scores[row], sep="\t", file=out)
    print(f"Reserved {len(first)} positions")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("sample", type=Path, help="December JSONL labels")
    parser.add_argument("binpack", type=Path)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--bots", type=Path, help="bot evaluation sample in JSON")
    args = parser.parse_args()
    prepare(args.sample, args.bots, args.directory)
    reserve(args.binpack, args.directory)
