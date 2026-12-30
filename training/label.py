import argparse
import io
import json
import random
import subprocess
from collections import Counter, deque
from collections.abc import Iterable, Iterator, Sequence
from concurrent.futures import ProcessPoolExecutor
from dataclasses import asdict
from itertools import batched, islice
from pathlib import Path
from typing import TextIO

import chess
import chess.engine
import chess.pgn
import zstandard
from records import (
    Candidate,
    Record,
    Row,
    Scored,
    Split,
    digest,
    placement,
    read_rows,
    reserved_placements,
)


class Options(Record):
    archive: Path
    output: Path
    teacher: Path
    net: Path
    classical: Path
    nodes: int
    count: int
    jobs: int
    seed: int
    balanced: bool
    exclude: Path | None


def split(game: str, seed: int) -> Split:
    bucket = random.Random(f"{seed}:{game}").randrange(10)
    return "validation" if bucket == 0 else "test" if bucket == 1 else "train"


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
    seen = reserved_placements()
    excluded_games: set[str] = set()
    for row in read_rows(previous) if previous else ():
        excluded_games.add(row.game)
        seen.add(placement(row.fen))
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
                fen = board.fen()
                pieces = placement(fen)
                if pieces not in seen:
                    seen.add(pieces)
                    yield Candidate(game=game_id, fen=fen, split=split_name)
            board.push(move)


def label(
    engine: chess.engine.SimpleEngine, candidate: Candidate, nodes: int
) -> Scored | None:
    board = chess.Board(candidate.fen)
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
    return Scored(
        game=candidate.game,
        fen=candidate.fen,
        split=candidate.split,
        cp=cp,
        depth=info["depth"],
        nodes=info["nodes"],
        bestmove=move.uci(),
    )


def label_batch(batch: Iterable[Candidate], options: Options) -> list[Scored]:
    engine = chess.engine.SimpleEngine.popen_uci(str(options.teacher.resolve()))
    try:
        engine.configure(
            {"Threads": 1, "Hash": 4, "EvalFile": str(options.net.resolve())}
        )
        scored = (label(engine, candidate, options.nodes) for candidate in batch)
        return [row for row in scored if row]
    finally:
        engine.quit()


def add_classical(binary: Path, rows: Sequence[Scored]) -> list[Row]:
    scores = subprocess.run(
        [binary],
        input="".join(row.fen + "\n" for row in rows),
        capture_output=True,
        text=True,
        check=True,
    ).stdout.splitlines()
    return [
        Row(
            game=row.game,
            fen=row.fen,
            split=row.split,
            cp=row.cp,
            depth=row.depth,
            nodes=row.nodes,
            bestmove=row.bestmove,
            classical_cp=float(cp),
        )
        for row, cp in zip(rows, scores, strict=True)
    ]


def labeled_batches(
    options: Options, positions: Iterable[Candidate]
) -> Iterator[list[Scored]]:
    size = min(2048, max(16, options.count // options.jobs))
    batches = batched(positions, size)
    with ProcessPoolExecutor(max_workers=options.jobs) as pool:
        pending = deque(
            pool.submit(label_batch, batch, options)
            for batch in islice(batches, options.jobs)
        )
        while pending:
            yield pending.popleft().result()
            if batch := next(batches, None):
                pending.append(pool.submit(label_batch, batch, options))


def generate(options: Options, stream: TextIO, output: TextIO) -> Counter[Split]:
    counts: Counter[Split] = Counter()
    positions = candidates(
        stream, options.seed, balanced=options.balanced, previous=options.exclude
    )
    remaining = options.count
    for batch in labeled_batches(options, positions):
        rows = add_classical(options.classical, batch[:remaining])
        for row in rows:
            output.write(json.dumps(asdict(row)) + "\n")
            counts[row.split] += 1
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
    options = Options.model_validate(vars(parser.parse_args()))
    if min(options.nodes, options.count, options.jobs) < 1:
        parser.error("nodes, count and jobs must be positive")
    with (
        options.archive.open("rb") as archive,
        zstandard.ZstdDecompressor().stream_reader(archive) as source,
        options.output.open("x") as out,
    ):
        counts = generate(options, io.TextIOWrapper(source, encoding="utf-8"), out)
    files = [options.archive, options.teacher, options.net, options.classical]
    files.append(options.output)
    if options.exclude:
        files.append(options.exclude)
    manifest = {
        "args": options.model_dump(mode="json"),
        "splits": counts,
        "sha256": {str(path): digest(path) for path in files},
    }
    options.output.with_suffix(".manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n"
    )


if __name__ == "__main__":
    main()
