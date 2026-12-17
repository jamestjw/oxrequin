import argparse
import chess
import chess.engine
import chess.pgn
import json
import sys


def score_cp(info, pov):
    score = info["score"].pov(pov)
    mate = score.mate()
    return {"cp": score.score(mate_score=100000), "mate": mate}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("pgn")
    parser.add_argument("--account", default="babysharkdoodoodoo")
    parser.add_argument("--stockfish", default="stockfish")
    parser.add_argument("--engine", default="_build/default/bin/main.exe")
    parser.add_argument("--depth", type=int, default=10)
    parser.add_argument("--threshold-cp", type=int, default=150)
    args = parser.parse_args()

    candidates = []
    skipped = []
    games = 0
    with open(args.pgn, encoding="utf-8") as source:
        while game := chess.pgn.read_game(source):
            games += 1
            if game.errors:
                skipped.append({"game_id": game.headers.get("GameId"), "reason": str(game.errors)})
                continue
            if game.headers.get("Variant", "Standard") != "Standard":
                skipped.append(
                    {"game_id": game.headers.get("GameId"), "reason": "unsupported variant"}
                )
                continue

            white = game.headers.get("White", "")
            black = game.headers.get("Black", "")
            if args.account.casefold() == white.casefold():
                bot_color = chess.WHITE
            elif args.account.casefold() == black.casefold():
                bot_color = chess.BLACK
            else:
                skipped.append(
                    {"game_id": game.headers.get("GameId"), "reason": "account not a player"}
                )
                continue

            board = game.board()
            for ply, move in enumerate(game.mainline_moves(), start=1):
                if board.turn == bot_color:
                    pre = board.copy()
                    san = board.san(move)
                    board.push(move)
                    post = board.copy()
                    candidates.append(
                        {
                            "game_id": game.headers.get("GameId"),
                            "url": game.headers.get("Site"),
                            "date_utc": game.headers.get("UTCDate"),
                            "ply": ply,
                            "move": san,
                            "pre_fen": pre.fen(),
                            "post_fen": post.fen(),
                            "bot_color": "white" if bot_color else "black",
                            "pre_board": pre,
                            "post_board": post,
                        }
                    )
                else:
                    board.push(move)

    bot_moves_reviewed = len(candidates)
    with chess.engine.SimpleEngine.popen_uci(args.stockfish) as reference:
        for entry in candidates:
            before = reference.analyse(entry.pop("pre_board"), chess.engine.Limit(depth=args.depth))
            after = reference.analyse(entry.pop("post_board"), chess.engine.Limit(depth=args.depth))
            pov = chess.WHITE if entry["bot_color"] == "white" else chess.BLACK
            entry["stockfish_before"] = score_cp(before, pov)
            entry["stockfish_after"] = score_cp(after, pov)
            before_mate = entry["stockfish_before"]["mate"]
            after_mate = entry["stockfish_after"]["mate"]
            if before_mate is None and after_mate is None:
                entry["stockfish_loss_cp"] = (
                    entry["stockfish_before"]["cp"] - entry["stockfish_after"]["cp"]
                )
            elif before_mate is None and after_mate is not None and after_mate < 0:
                entry["stockfish_loss_cp"] = (
                    100000 if entry["stockfish_before"]["cp"] > -500 else 0
                )
            elif before_mate is not None and before_mate > 0 and after_mate is not None and after_mate < 0:
                entry["stockfish_loss_cp"] = 100000
            else:
                entry["stockfish_loss_cp"] = 0
            entry["stockfish_pv_before"] = chess.Board(entry["pre_fen"]).variation_san(
                before.get("pv", [])
            )
            entry["candidate"] = entry["stockfish_loss_cp"] >= args.threshold_cp
            entry["loss_kind"] = (
                "mate"
                if entry["stockfish_loss_cp"] == 100000
                else "centipawns"
            )

    candidates = [entry for entry in candidates if entry["candidate"]]
    with chess.engine.SimpleEngine.popen_uci(args.engine) as engine:
        for entry in candidates:
            board = chess.Board(entry["post_fen"])
            info = engine.analyse(board, chess.engine.Limit(depth=args.depth))
            entry["oxrequin"] = score_cp(info, chess.WHITE if entry["bot_color"] == "white" else chess.BLACK)
            entry["oxrequin_depth"] = info.get("depth")
            entry["oxrequin_pv"] = board.variation_san(info.get("pv", []))

    print(
        json.dumps(
            {
                "account": args.account,
                "games": games,
                "bot_moves_reviewed": bot_moves_reviewed,
                "threshold_cp": args.threshold_cp,
                "depth": args.depth,
                "candidates": candidates,
                "skipped": skipped,
            },
            default=lambda value: value.uci() if isinstance(value, chess.Move) else str(value),
            indent=2,
        )
    )


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, chess.engine.EngineError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
