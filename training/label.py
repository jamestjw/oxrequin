import argparse
import hashlib
import io
import json
import random
import subprocess
from collections import Counter, deque
from collections.abc import Iterable, Iterator, Sequence
from concurrent.futures import ProcessPoolExecutor
from itertools import batched, islice
from pathlib import Path
from typing import BinaryIO, Literal, TextIO, TypedDict, cast

import chess
import chess.engine
import chess.pgn
import zstandard

type Split = Literal["train", "validation", "test"]


class Candidate(TypedDict):
    game: str
    fen: str
    split: Split


class Score(TypedDict):
    cp: int
    depth: int
    nodes: int
    bestmove: str


class Scored(Candidate, Score):
    pass


class Row(Scored):
    classical_cp: float


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def split(game: str, seed: int) -> Split:
    bucket = random.Random(f"{seed}:{game}").randrange(10)
    return "validation" if bucket == 0 else "test" if bucket == 1 else "train"


def key(board: chess.Board) -> str:
    return (board if board.turn else board.mirror()).board_fen()


def exclusions(previous: Path | None) -> tuple[set[str], set[str]]:
    seen: set[str] = set()
    games: set[str] = set()
    for path in ("bin/balanced-2000.epd", "test/fixtures/tactics.epd"):
        for line in Path(path).read_text().splitlines():
            if line.strip() and not line.startswith("#"):
                seen.add(key(chess.Board(" ".join(line.split()[:4]))))
    if previous:
        with previous.open() as stream:
            for row in map(json.loads, stream):
                games.add(row["game"])
                seen.add(key(chess.Board(row["fen"])))
    return seen, games


def material_gap(board: chess.Board) -> int:
    return abs(
        sum(
            value
            * (
                chess.popcount(pieces & board.occupied_co[chess.WHITE])
                - chess.popcount(pieces & board.occupied_co[chess.BLACK])
            )
            for value, pieces in (
                (1, board.pawns),
                (3, board.knights),
                (3, board.bishops),
                (5, board.rooks),
                (9, board.queens),
            )
        )
    )


def candidates(
    stream: TextIO, seed: int, *, balanced: bool = False, previous: Path | None = None
) -> Iterator[Candidate]:
    seen, excluded_games = exclusions(previous)
    rng = random.Random(seed)
    while game := chess.pgn.read_game(stream):
        if game.errors or game.headers.get("Variant", "Standard") != "Standard":
            continue
        game_id = game.headers["Site"].rsplit("/", 1)[-1]
        if game_id in excluded_games:
            continue
        split_name = split(game_id, seed)
        rebalance = balanced and split_name == "train"
        sampler = random.Random(f"sample:{seed}:{game_id}") if balanced else rng
        moves = list(game.mainline_moves())
        plies = range(16, len(moves))
        selected = set(sampler.sample(plies, min(12 if rebalance else 8, len(plies))))
        if rebalance:
            selected.update(range(max(16, len(moves) - 8), len(moves)))
        board = game.board()
        for ply, move in enumerate(moves):
            if (
                ply in selected
                and chess.popcount(board.occupied) > 5
                and not board.is_check()
                and not board.is_game_over()
                and (
                    not rebalance
                    or chess.popcount(board.occupied) <= 12
                    or material_gap(board) <= 1
                    or sampler.random() < 0.25
                )
            ):
                placement_key = key(board)
                if placement_key not in seen:
                    seen.add(placement_key)
                    yield {"game": game_id, "fen": board.fen(), "split": split_name}
            board.push(move)


def label(
    engine: chess.engine.SimpleEngine, board: chess.Board, nodes: int
) -> Score | None:
    info = engine.analyse(
        board,
        chess.engine.Limit(nodes=nodes),
        game=object(),
        info=chess.engine.INFO_BASIC | chess.engine.INFO_SCORE | chess.engine.INFO_PV,
    )
    if info.get("lowerbound") or info.get("upperbound") or not info.get("pv"):
        return None
    if not ("score" in info and "pv" in info and "depth" in info and "nodes" in info):
        raise ValueError("incomplete engine analysis")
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


def process(batch: Iterable[Candidate], args: argparse.Namespace) -> list[Scored]:
    rows: list[Scored] = []
    engine = chess.engine.SimpleEngine.popen_uci(str(args.teacher.resolve()))
    try:
        engine.configure({"Threads": 1, "Hash": 4, "EvalFile": str(args.net.resolve())})
        for row in batch:
            score = label(engine, chess.Board(row["fen"]), args.nodes)
            if score is not None:
                rows.append({**row, **score})
    finally:
        engine.quit()
    return rows


def classical(binary: Path, rows: Sequence[Scored]) -> list[Row]:
    scores = subprocess.run(
        [binary],
        input="".join(row["fen"] + "\n" for row in rows),
        capture_output=True,
        text=True,
        check=True,
    ).stdout.splitlines()
    return [
        {**row, "classical_cp": float(cp)} for row, cp in zip(rows, scores, strict=True)
    ]


def labeled_batches(
    args: argparse.Namespace, positions: Iterable[Candidate]
) -> Iterator[list[Scored]]:
    size = min(2048, max(16, args.count // args.jobs))
    batches = batched(positions, size)
    with ProcessPoolExecutor(max_workers=args.jobs) as pool:
        pending = deque(
            pool.submit(process, batch, args) for batch in islice(batches, args.jobs)
        )
        while pending:
            yield pending.popleft().result()
            if batch := next(batches, None):
                pending.append(pool.submit(process, batch, args))


def generate(
    args: argparse.Namespace, stream: TextIO, output: TextIO
) -> Counter[Split]:
    counts: Counter[Split] = Counter()
    positions = candidates(
        stream, args.seed, balanced=args.balanced, previous=args.exclude
    )
    remaining = args.count
    for batch in labeled_batches(args, positions):
        rows = classical(args.classical, batch[:remaining])
        for row in rows:
            output.write(json.dumps(row) + "\n")
            counts[row["split"]] += 1
        remaining -= len(rows)
        output.flush()
        if not remaining or remaining // 10000 != (remaining + len(rows)) // 10000:
            print(dict(counts), flush=True)
        if not remaining:
            break
    if remaining:
        raise ValueError("archive exhausted before reaching requested count")
    return counts


def main() -> None:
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
    parser.add_argument(
        "--balanced",
        action="store_true",
        help="favor equal material and endgames in training",
    )
    parser.add_argument(
        "--exclude", type=Path, help="exclude games and inputs from earlier JSONL data"
    )
    args = parser.parse_args()
    if min(args.nodes, args.count, args.jobs) < 1:
        parser.error("nodes, count and jobs must be positive")
    archive: Path = args.archive
    with (
        cast(BinaryIO, zstandard.open(archive, "rb")) as source,
        args.output.open("x") as out,
    ):
        counts = generate(args, io.TextIOWrapper(source, encoding="utf-8"), out)
    files = (archive, args.teacher, args.net, args.classical, args.output)
    if args.exclude:
        files += (args.exclude,)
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
