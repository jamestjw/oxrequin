import argparse
import json
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import chess
import chess.engine


def play(base, trial, opening, color, depth):
    board = chess.Board()
    for move in opening.split():
        board.push_san(move)
    limit = chess.engine.Limit(depth=depth)
    depths = Counter()
    with (
        chess.engine.SimpleEngine.popen_uci(base) as baseline,
        chess.engine.SimpleEngine.popen_uci(trial) as candidate,
    ):
        while not (outcome := board.outcome(claim_draw=True)):
            if board.ply() >= 300:
                raise RuntimeError(f"Unfinished game after 300 plies: {opening}")
            engine = candidate if board.turn == color else baseline
            result = engine.play(board, limit, info=chess.engine.INFO_ALL)
            info = result.info
            if result.move not in board.legal_moves or "string" in info:
                raise RuntimeError(f"Invalid response at {board.fen()}: {result}")
            if info["depth"] != depth and not info["score"].is_mate():
                raise RuntimeError(f"Incomplete search at {board.fen()}: {info}")
            depths[info["depth"]] += 1
            board.push(result.move)
    return {
        "opening": opening,
        "trial": chess.COLOR_NAMES[color],
        "requested_depth": depth,
        "depths": depths,
        "score": 0.5 if outcome.winner is None else int(outcome.winner == color),
        "reason": outcome.termination.name,
        "moves": " ".join(move.uci() for move in board.move_stack),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("base")
    parser.add_argument("trial")
    parser.add_argument("--depth", type=int, default=8)
    args = parser.parse_args()
    if args.depth < 8:
        parser.error("--depth must be at least 8")
    openings = Path(__file__).with_name("openings.txt").read_text().splitlines()
    scores = []
    with ThreadPoolExecutor(2) as pool:
        for opening in openings:
            games = [
                pool.submit(play, args.base, args.trial, opening, color, args.depth)
                for color in chess.COLORS
            ]
            for game in games:
                result = game.result()
                print(json.dumps(result), flush=True)
                scores.append(result["score"])
    print(
        json.dumps(
            {
                "wins": scores.count(1),
                "draws": scores.count(0.5),
                "losses": scores.count(0),
            }
        )
    )


if __name__ == "__main__":
    main()
