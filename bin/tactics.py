# /// script
# requires-python = ">=3.12"
# dependencies = ["chess==1.*", "pydantic==2.*"]
# ///
import argparse
import json
import subprocess
from collections.abc import Sequence
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Literal

import chess
from builds import ROOT, build, engine_env, resolve
from records import (
    Effort,
    Iteration,
    Record,
    Score,
    Search,
    Side,
    Sides,
    TacticalReport,
    TacticalResult,
    TacticalSummary,
)

SUITE = ROOT / "test/fixtures/tactics.epd"


@dataclass(frozen=True, kw_only=True)
class Case:
    name: str
    board: chess.Board
    expected: list[str]

    def position(self) -> str:
        fen = self.board.root().fen(en_passant="fen")
        moves = " ".join(move.uci() for move in self.board.move_stack)
        return f"position fen {fen}" + (f" moves {moves}" if moves else "")


@dataclass(frozen=True, kw_only=True)
class Limit:
    kind: Literal["depth", "movetime"]
    value: int

    def __str__(self) -> str:
        return f"{self.kind} {self.value}"

    def timeout(self) -> float:
        return 300 + (self.value / 1000 if self.kind == "movetime" else 0)


class SuiteOptions(Record):
    suite: str
    depth: int | None
    movetime: int | None

    def limit(self) -> Limit:
        if self.movetime:
            return Limit(kind="movetime", value=self.movetime)
        return Limit(kind="depth", value=self.depth or 7)


class Options(SuiteOptions):
    directory: Path
    base: str
    candidate: str


def replay(history: str) -> chess.Board:
    board = chess.Board()
    for move in history.split():
        board.push_uci(move)
    return board


def read_case(line: str, fallback: str) -> Case:
    board, operations = chess.Board.from_epd(line)
    name = operations.get("id", fallback)
    best = operations.get("bm")
    history = operations.get("history")
    if (
        not board.is_valid()
        or not isinstance(name, str)
        or not isinstance(history, str | None)
        or not (best and isinstance(best, list))
    ):
        raise ValueError("need a valid position, bm moves, and text id and history")
    if history:
        replayed = replay(history)
        if replayed.epd() != board.epd():
            raise ValueError("history does not reach position")
        board = replayed
    return Case(name=name, board=board, expected=[move.uci() for move in best])


def load(suite: str) -> list[Case]:
    cases: dict[str, Case] = {}
    path = SUITE if suite == "all" else Path(suite)
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        try:
            case = read_case(line, f"{path.stem}:{number}")
        except ValueError as error:
            raise ValueError(f"{path}:{number}: {error}") from error
        if case.name in cases:
            raise ValueError(f"{path}:{number}: repeated id {case.name}")
        cases[case.name] = case
    if not cases:
        raise ValueError(f"Empty suite: {path}")
    return list(cases.values())


def leaves_threefold(board: chess.Board, moves: Sequence[str]) -> bool:
    position = board.copy()
    past = False
    for move in moves:
        past = past or position.is_repetition(3)
        position.push_uci(move)
    return past


def read_iteration(line: str, case: Case) -> Iteration:
    fields = line.split()

    def after(key: str) -> int:
        return fields.index(key) + 1

    nodes = int(fields[after("nodes")])
    score = after("score")
    pv = fields[after("pv") :]
    return Iteration(
        depth=int(fields[after("depth")]),
        seldepth=int(fields[after("seldepth")]) if "seldepth" in fields else None,
        nodes=nodes,
        cpu_ms=1000 * nodes / int(fields[after("nps")]),
        score=Score.parse(" ".join(fields[score : score + 2])),
        pv=pv,
        past_threefold=leaves_threefold(case.board, pv),
        hit=pv[0] in case.expected,
    )


def read_search(text: str, case: Case, limit: Limit) -> Search:
    iterations: list[Iteration] = []
    best = None
    for line in text.splitlines():
        if line.startswith("bestmove "):
            best = line.split()[1]
        elif line.startswith("info depth "):
            iterations.append(read_iteration(line, case))
        elif line.startswith("info string"):
            raise ValueError(line)
    if best is None or not iterations or best != iterations[-1].pv[0]:
        raise ValueError(f"Missing or inconsistent search result: {text}")
    last = iterations[-1]
    if (
        limit.kind == "depth"
        and last.depth != limit.value
        and last.score.kind != "mate"
    ):
        raise ValueError(f"Incomplete search: {text}")
    stable = None
    for iteration in reversed(iterations):
        if not iteration.hit:
            break
        stable = iteration
    depths = [row.seldepth for row in iterations if row.seldepth is not None]
    return Search(
        best=best,
        solved=best in case.expected,
        first=next((row for row in iterations if row.hit), None),
        max_seldepth=max(depths, default=None),
        stable=stable,
        iterations=iterations,
    )


def effort(searches: Sequence[Search]) -> Effort:
    stable = [search.stable for search in searches if search.stable]
    return Effort(
        nodes=sum(row.nodes for row in stable),
        cpu_ms=sum(row.cpu_ms for row in stable),
    )


def summarize(results: dict[str, TacticalResult], limit: Limit) -> TacticalSummary:
    def past_threefold(searches: dict[str, Search]) -> list[str]:
        return [
            name
            for name, search in searches.items()
            if any(row.past_threefold for row in search.iterations)
        ]

    searches = Sides(
        baseline={name: result.baseline for name, result in results.items()},
        candidate={name: result.candidate for name, result in results.items()},
    )
    solved = searches.map(
        lambda found: {name for name, search in found.items() if search.solved}
    )
    common = solved.baseline & solved.candidate
    gains = solved.candidate - common
    regressions = solved.baseline - common
    return TacticalSummary(
        limit=str(limit),
        positions=len(results),
        solved=solved.map(len),
        common_solves=len(common),
        to_stable=searches.map(
            lambda found: effort([found[name] for name in results if name in common])
        ),
        gains=[name for name in results if name in gains],
        regressions=[name for name in results if name in regressions],
        past_threefold=searches.map(past_threefold),
    )


def compare(
    directory: Path,
    cases: Sequence[Case],
    limit: Limit,
    *,
    candidate_net: Path | None = None,
) -> TacticalSummary:
    env = engine_env()

    def search(side: Side, case: Case) -> Search:
        command: list[str | Path] = [directory.resolve() / side]
        if candidate_net and side == "candidate":
            command += ["--eval-file", candidate_net]
        text = subprocess.check_output(
            command,
            env=env,
            input=f"{case.position()}\ngo {limit}\nquit\n",
            text=True,
            timeout=limit.timeout(),
        )
        return read_search(text, case, limit)

    def describe(search: Search) -> str:
        stable = search.stable.depth if search.stable else "-"
        return f"{search.best} stable={stable} nodes={search.iterations[-1].nodes}"

    results: dict[str, TacticalResult] = {}
    for case in cases:
        result = TacticalResult(
            position=case.position(),
            expected=case.expected,
            baseline=search("baseline", case),
            candidate=search("candidate", case),
        )
        results[case.name] = result
        print(
            case.name,
            describe(result.baseline),
            describe(result.candidate),
            flush=True,
        )
    summary = summarize(results, limit)
    print(summary.to_json(indent=None))
    report = TacticalReport(summary=summary, cases=results)
    (directory / "tactics.json").write_text(report.to_json() + "\n")
    return summary


def positive(value: str) -> int:
    number = int(value)
    if number <= 0:
        raise argparse.ArgumentTypeError("must be positive")
    return number


def add_suite_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--suite", default="all", help="all or path to a bm EPD")
    limit = parser.add_mutually_exclusive_group()
    limit.add_argument("--depth", type=positive)
    limit.add_argument("--movetime", type=positive, help="milliseconds per position")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("--base", required=True)
    parser.add_argument("--candidate", default="HEAD")
    add_suite_arguments(parser)
    options = Options.model_validate(vars(parser.parse_args()))
    cases = load(options.suite)
    commits = Sides(
        baseline=resolve(options.base), candidate=resolve(options.candidate)
    )
    options.directory.mkdir(parents=True)
    for side, commit in commits:
        build(commit, options.directory, side)
    (options.directory / "manifest.json").write_text(
        json.dumps({"commits": asdict(commits)}, indent=2) + "\n"
    )
    compare(options.directory, cases, options.limit())


if __name__ == "__main__":
    main()
