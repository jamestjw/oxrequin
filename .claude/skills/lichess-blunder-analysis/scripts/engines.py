import os
from collections.abc import Callable, Iterable
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from queue import SimpleQueue

import chess
import chess.engine

from models import Environment, Line, command, digest

IMAGE = "ghcr.io/jamestjw/oxrequin"
TABLES = Path("analysis/syzygy")
SUMS = "deploy/syzygy.sha256"
PROBE = "8/8/8/4k3/8/8/4P3/4K2R w - - 0 1"
BOT_THREADS = 2
BOT_OVERHEAD = 100


def siblings(cpu: int) -> frozenset[int]:
    text = Path(f"/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list").read_text()
    found: set[int] = set()
    for part in text.strip().split(","):
        first, _, last = part.partition("-")
        found.update(range(int(first), int(last or first) + 1))
    return frozenset(found)


def match_affinities() -> Iterable[set[int]]:
    for entry in Path("/proc").glob("[0-9]*"):
        try:
            if (entry / "comm").read_text().strip() in ("fastchess", "cutechess-cli"):
                yield os.sched_getaffinity(int(entry.name))
        except (FileNotFoundError, ProcessLookupError):
            continue


def free_cores() -> list[frozenset[int]]:
    cores = {siblings(cpu) for cpu in os.sched_getaffinity(0)}
    busy = {cpu for affinity in match_affinities() for cpu in affinity}
    free = sorted((core for core in cores if not core & busy), key=min)
    if not free:
        raise ValueError("engine matches use every core; wait for them to finish")
    return free


def pool_map[T, R](
    make: Callable[[], chess.engine.SimpleEngine],
    count: int,
    work: Callable[[chess.engine.SimpleEngine, T], R],
    items: list[T],
) -> list[R]:
    engines: list[chess.engine.SimpleEngine] = []
    idle: SimpleQueue[chess.engine.SimpleEngine] = SimpleQueue()

    def call(item: T) -> R:
        engine = idle.get()
        try:
            return work(engine, item)
        finally:
            idle.put(engine)

    try:
        for _ in range(min(count, len(items))):
            engines.append(make())
            idle.put(engines[-1])
        with ThreadPoolExecutor(max(1, len(engines))) as executor:
            jobs = [executor.submit(call, item) for item in items]
            try:
                return [job.result() for job in jobs]
            except BaseException:
                executor.shutdown(wait=False, cancel_futures=True)
                raise
    finally:
        for engine in engines:
            engine.close()


def stockfish() -> chess.engine.SimpleEngine:
    engine = chess.engine.SimpleEngine.popen_uci("stockfish", timeout=60)
    engine.configure({"Threads": 1, "Hash": 128, "SyzygyPath": str(TABLES.resolve())})
    return engine


def oxrequin(image: str, cores: list[frozenset[int]]) -> chess.engine.SimpleEngine:
    cpus = ",".join(str(cpu) for core in cores for cpu in sorted(core))
    engine = chess.engine.SimpleEngine.popen_uci(
        ["docker", "run", "--rm", "-i", "--network", "none", "--cpuset-cpus", cpus, image],
        timeout=60,
    )
    engine.configure({"Threads": BOT_THREADS, "Move Overhead": BOT_OVERHEAD})
    return engine


def value(score: chess.engine.Score) -> int:
    return score.score(mate_score=10000)


def search(
    engine: chess.engine.SimpleEngine,
    board: chess.Board,
    limit: chess.engine.Limit,
    move: chess.Move | None = None,
) -> Line:
    info = engine.analyse(board, limit, game=object(), root_moves=None if move is None else [move])
    pv = info.get("pv")
    score = info.get("score")
    if not pv or score is None or (move is not None and pv[0] != move):
        raise ValueError(f"the engine gave no usable result for {board.fen()}")
    return Line(
        move=pv[0].uci(),
        san=board.san(pv[0]),
        value=value(score.pov(board.turn)),
        depth=info.get("depth", 0),
        pv=board.variation_san(pv[:12]),
    )


def table_hits(engine: chess.engine.SimpleEngine) -> int:
    info = engine.analyse(chess.Board(PROBE), chess.engine.Limit(depth=8), game=object())
    return info.get("tbhits", 0)


def verify_tables(image: str, tag: str) -> int:
    sums = [line.split() for line in command("git", "show", f"{tag}:{SUMS}").splitlines() if line.strip()]
    if any(not (TABLES / name).exists() for _, name in sums):
        TABLES.mkdir(parents=True, exist_ok=True)
        container = command("docker", "create", image)
        try:
            command("docker", "cp", f"{container}:/app/syzygy/.", str(TABLES))
        finally:
            command("docker", "rm", container)
    wrong = [name for sha, name in sums if not (TABLES / name).exists() or digest(TABLES / name) != sha]
    if wrong or not sums:
        raise ValueError(f"{len(wrong)} tablebase files in {TABLES} are missing or wrong: {wrong[:3]}")
    return len(sums)


def check(tag: str | None) -> Environment:
    command("git", "fetch", "--quiet", "--tags", "origin")
    tag = tag or command("git", "tag", "--list", "v*", "--sort=-v:refname").splitlines()[0]
    image = f"{IMAGE}:{tag.removeprefix('v')}"
    command("docker", "pull", "--quiet", image)
    tables = verify_tables(image, tag)
    engine = oxrequin(image, free_cores())
    try:
        name = engine.id["name"]
        engine_hits = table_hits(engine)
    finally:
        engine.close()
    reference = stockfish()
    try:
        reference_name = reference.id["name"]
        reference_hits = table_hits(reference)
    finally:
        reference.close()
    if "NNUE" not in name:
        raise ValueError(f"{image} started without its network: {name}")
    if not engine_hits or not reference_hits:
        raise ValueError(f"tables not probed: OxRequin {engine_hits}, Stockfish {reference_hits} hits")
    return Environment(
        image=image,
        image_id=command("docker", "image", "inspect", "--format", "{{.Id}}", image),
        engine=name,
        commits_after_release=int(command("git", "rev-list", "--count", f"{tag}..origin/main")),
        stockfish=reference_name,
        tables=tables,
        engine_table_hits=engine_hits,
        stockfish_table_hits=reference_hits,
    )
