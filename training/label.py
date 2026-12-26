import argparse
import hashlib
import io
import json
import random
import subprocess
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from itertools import batched, islice
from pathlib import Path

import chess
import chess.engine
import chess.pgn
import zstandard


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def split(game, seed):
    bucket = random.Random(f"{seed}:{game}").randrange(10)
    return "validation" if bucket == 0 else "test" if bucket == 1 else "train"


def key(board):
    return (board if board.turn else board.mirror()).board_fen()


def candidates(stream, seed):
    seen = set()
    for path in ("bin/balanced-2000.epd", "test/fixtures/tactics.epd"):
        for line in Path(path).read_text().splitlines():
            if line.strip() and not line.startswith("#"):
                seen.add(key(chess.Board(" ".join(line.split()[:4]))))
    rng = random.Random(seed)
    while game := chess.pgn.read_game(stream):
        if game.errors or game.headers.get("Variant", "Standard") != "Standard":
            continue
        game_id = game.headers["Site"].rsplit("/", 1)[-1]
        subset = split(game_id, seed)
        moves = list(game.mainline_moves())
        plies = range(16, len(moves))
        selected = set(rng.sample(plies, min(8, len(plies))))
        board = game.board()
        for ply, move in enumerate(moves):
            if (
                ply in selected
                and chess.popcount(board.occupied) > 5
                and not board.is_check()
                and not board.is_game_over()
            ):
                features = key(board)
                if features not in seen:
                    seen.add(features)
                    yield {"game": game_id, "fen": board.fen(), "split": subset}
            board.push(move)


def label(engine, board, nodes):
    info = engine.analyse(
        board,
        chess.engine.Limit(nodes=nodes),
        game=object(),
        info=chess.engine.INFO_BASIC | chess.engine.INFO_SCORE | chess.engine.INFO_PV,
    )
    if info.get("lowerbound") or info.get("upperbound") or not info.get("pv"):
        return None
    cp = info["score"].relative.score()
    move = info["pv"][0]
    if cp is None or board.is_capture(move) or move.promotion:
        return None
    return {
        "cp": cp,
        "depth": info["depth"],
        "nodes": info["nodes"],
        "bestmove": move.uci(),
    }


def process(batch, args):
    rows = []
    engine = chess.engine.SimpleEngine.popen_uci(str(args.teacher.resolve()))
    try:
        engine.configure({"Threads": 1, "Hash": 4, "EvalFile": str(args.net.resolve())})
        for row in batch:
            score = label(engine, chess.Board(row["fen"]), args.nodes)
            if score is not None:
                rows.append(row | score)
    finally:
        engine.quit()
    return rows


def classical(binary, rows):
    scores = subprocess.run(
        [binary],
        input="".join(row["fen"] + "\n" for row in rows),
        capture_output=True,
        text=True,
        check=True,
    ).stdout.splitlines()
    return [
        row | {"classical_cp": float(cp)} for row, cp in zip(rows, scores, strict=True)
    ]


def generate(args, stream, output):
    counts = Counter()
    positions = candidates(stream, args.seed)
    remaining = args.count
    with ProcessPoolExecutor(max_workers=args.jobs) as pool:
        while remaining:
            size = min(2048, max(16, 2 * remaining // args.jobs))
            batches = list(islice(batched(positions, size), args.jobs))
            if not batches:
                raise ValueError("archive exhausted before reaching requested count")
            futures = [pool.submit(process, batch, args) for batch in batches]
            for future in futures:
                rows = classical(args.classical, future.result()[:remaining])
                for row in rows:
                    output.write(json.dumps(row) + "\n")
                    counts[row["split"]] += 1
                remaining -= len(rows)
            output.flush()
            print(dict(counts), flush=True)
    return counts


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("archive", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--teacher", required=True, type=Path)
    parser.add_argument("--net", required=True, type=Path)
    parser.add_argument(
        "--classical", type=Path, default=Path("_build/default/bin/eval_positions.exe")
    )
    parser.add_argument("--nodes", type=int, default=5000)
    parser.add_argument("--count", type=int, default=100_000)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--seed", type=int, default=126)
    args = parser.parse_args()
    if min(args.nodes, args.count, args.jobs) < 1:
        parser.error("nodes, count and jobs must be positive")
    with zstandard.open(args.archive, "rb") as source, args.output.open("x") as out:
        counts = generate(args, io.TextIOWrapper(source, encoding="utf-8"), out)
    files = (args.archive, args.teacher, args.net, args.classical, args.output)
    manifest = {
        "args": vars(args),
        "splits": counts,
        "sha256": {str(path): digest(path) for path in files},
    }
    args.output.with_suffix(".manifest.json").write_text(
        json.dumps(manifest, default=str, indent=2) + "\n"
    )


if __name__ == "__main__":
    main()
