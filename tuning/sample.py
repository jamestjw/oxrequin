import argparse
import hashlib
import re
from concurrent.futures import ProcessPoolExecutor
from itertools import islice

import chess
import zstandard


def games(lines):
    headers = {}
    for line in lines:
        if line.startswith("["):
            name, _, value = line.partition(" ")
            headers[name[1:]] = value.strip()[1:-2]
        elif line.startswith("1."):
            h, headers = headers, {}
            if h.get("Termination") != "Normal" or h.get("Event") not in {
                "Rated Blitz game",
                "Rated Rapid game",
                "Rated Classical game",
            }:
                continue
            if min(int(h["WhiteElo"]), int(h["BlackElo"])) < 1900:
                continue
            score = {"1-0": 1, "0-1": 0, "1/2-1/2": 0.5}[h["Result"]]
            game = hashlib.sha256(h["Site"].encode()).hexdigest()[:16]
            yield game, score, line


def sample(data):
    game, score, line = data
    moves = re.sub(r"\{[^}]*\}|\d+\.+", "", line).split()[:-1]
    board = chess.Board()
    positions = []
    start = 18 + int(game, 16) % 5
    for ply, san in enumerate(moves, 1):
        board.push_san(san.rstrip("!?"))
        if ply >= start and (ply - start) % 5 == 0 and not board.is_check():
            positions.append((game, score, board.fen()))
    return positions


def main():
    parser = argparse.ArgumentParser(
        description="Sample Lichess standard monthly PGN dumps"
    )
    parser.add_argument("archive")
    parser.add_argument("--games", type=int, default=50000)
    args = parser.parse_args()
    seen = set()
    with zstandard.open(args.archive, "rt") as lines, ProcessPoolExecutor(6) as pool:
        source = games(lines)
        remaining = args.games
        while remaining > 0:
            batch = list(islice(source, min(remaining, 1000)))
            if not batch:
                break
            remaining -= len(batch)
            for positions in pool.map(sample, batch, chunksize=16):
                for game, score, fen in positions:
                    key = fen.rsplit(" ", 2)[0]
                    if key not in seen:
                        seen.add(key)
                        print(game, score, fen, sep="\t")


if __name__ == "__main__":
    main()
