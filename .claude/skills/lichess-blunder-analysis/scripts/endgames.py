from dataclasses import dataclass
from pathlib import Path

import chess
import chess.syzygy

from models import Game

TABLE_PIECES = 5
WIN = 2


@dataclass(frozen=True)
class MissedWin:
    game: str
    account: str
    ply: int
    ending: str
    reason: str


def ending(board: chess.Board, color: chess.Color) -> str:
    def side(of: chess.Color) -> str:
        return "".join(
            chess.piece_symbol(kind).upper() * len(board.pieces(kind, of)) for kind in reversed(chess.PIECE_TYPES)
        )

    return f"{side(color)} v {side(not color)}"


def missed_win(game: Game, color: chess.Color, tables: chess.syzygy.Tablebase) -> MissedWin | None:
    if game.skip_reason() or game.score(color) == 1:
        return None
    nodes = game.nodes()
    won: tuple[int, str] | None = None
    spoiled: str | None = None
    board = nodes[0].parent.board() if nodes else chess.Board()
    for node in nodes:
        board.push(node.move)
        if len(board.piece_map()) > TABLE_PIECES or board.castling_rights:
            continue
        result = tables.probe_wdl(board) * (1 if board.turn == color else -1)
        if result == WIN and board.halfmove_clock == 0 and (won is None or spoiled):
            won, spoiled = (node.ply(), ending(board, color)), None
        elif result != WIN and won and spoiled is None:
            number = (node.ply() + 1) // 2
            spoiled = f"{number}{'.' if node.ply() % 2 else '...'}{node.san()} gave the win away"
    if won is None:
        return None
    if spoiled is None:
        if board.halfmove_clock >= 100:
            spoiled = "50-move rule"
        elif board.is_repetition(3):
            spoiled = "repetition"
        else:
            spoiled = f"game ended by {game.status}"
    return MissedWin(game=game.id, account=game.bots()[color], ply=won[0], ending=won[1], reason=spoiled)


def missed_wins(games: list[Game], directory: Path) -> list[MissedWin]:
    with chess.syzygy.open_tablebase(str(directory)) as tables:
        return [found for game in games for color in game.bots() if (found := missed_win(game, color, tables))]
