# /// script
# requires-python = ">=3.12"
# dependencies = ["chess==1.*", "pydantic==2.*"]
# ///
import argparse
import fcntl
import hashlib
import os
import platform
import shutil
import signal
import statistics
import subprocess
from collections import deque
from collections.abc import Sequence
from datetime import UTC, datetime
from pathlib import Path
from types import FrameType
from typing import IO, Annotated, Literal

import compare_bench
import tactics
from builds import PERFT_DEPTH, ROOT, build, digest, engine_env, output, resolve
from pydantic import Field, TypeAdapter, ValidationError
from records import (
    CHECKPOINT,
    FastchessState,
    Manifest,
    PendingMatch,
    Preset,
    Record,
    Report,
    ScoredMatch,
    Side,
    Sides,
    Sprt,
    Statistics,
    Timing,
    TournamentFinished,
    UnscoredMatch,
)

DEFAULT_BOOK = ROOT / "bin/balanced-2000.epd"
DEVELOPMENT_PAIRS = 1500
PRESETS: dict[Preset, str] = {
    "smoke": "tc=2+0.02",
    "stc": "tc=5+0.05",
    "ltc": "tc=30+0.3",
    "depth": "depth=10",
}
BOUNDS: dict[Sprt, tuple[int, int]] = {"gain": (0, 5), "non-regression": (-5, 0)}
NETWORK = "candidate.nnue"


class HistoryOptions(Record):
    action: Literal["history"]
    directory: Path


class ResumeOptions(Record):
    action: Literal["resume"]
    directory: Path
    fastchess: str


class MatchOptions(Record):
    directory: Path
    fastchess: str
    base: str
    candidate: str
    candidate_net: Path | None
    preset: Preset
    pairs: int
    jobs: int
    seed: int
    book: Path | None
    holdout: bool
    sprt: Sprt | None


class StartOptions(MatchOptions):
    action: Literal["start"]


class RunOptions(MatchOptions, tactics.SuiteOptions):
    action: Literal["run"]
    repeats: int


OPTIONS: TypeAdapter[HistoryOptions | ResumeOptions | StartOptions | RunOptions] = (
    TypeAdapter(
        Annotated[
            HistoryOptions | ResumeOptions | StartOptions | RunOptions,
            Field(discriminator="action"),
        ]
    )
)


def benchmark(
    directory: Path, repeats: int, *, fingerprint: str | None = None
) -> Sides[Timing]:
    def measure(side: Side, repeat: int) -> compare_bench.Bench:
        log = directory / f"{side}-{repeat}.txt"
        network = fingerprint if side == "candidate" else None
        args = ["--eval-file", str(directory / NETWORK)] if network else []
        bench = compare_bench.run(
            directory / f"{side}.bench", args, log, env=engine_env()
        )
        if network and not log.read_text().startswith(f"EvalFile {network}\n"):
            raise ValueError("Candidate benchmark did not confirm the network")
        return bench

    def summarize(runs: Sequence[compare_bench.Bench]) -> Timing:
        cases = runs[0].cases
        if any(run.cases != cases for run in runs):
            raise ValueError("Inconsistent benchmark within a revision")
        samples = [run.seconds for run in runs]
        return Timing(
            median_seconds=statistics.median(samples),
            samples=samples,
            nodes=sum(case.nodes for case in cases),
        )

    runs: Sides[list[compare_bench.Bench]] = Sides(baseline=[], candidate=[])
    for repeat in range(repeats):
        sides = list(runs)
        for side, benches in reversed(sides) if repeat % 2 else sides:
            benches.append(measure(side, repeat))
    names = runs.map(lambda benches: [case.name for case in benches[0].cases])
    if names.baseline != names.candidate:
        raise ValueError("Benchmark suites differ")
    return runs.map(summarize)


def save_report(directory: Path, report: Report) -> None:
    text = report.to_json()
    (directory / "report.json").write_text(text + "\n")
    print(text, flush=True)


def prepare_book(
    directory: Path, book: Path | None, *, holdout: bool
) -> tuple[Path, int]:
    if book:
        target = directory / ("book" + book.suffix.lower())
        shutil.copyfile(book, target)
    else:
        target = directory / "book.epd"
        openings = DEFAULT_BOOK.read_text().splitlines()
        development = slice(DEVELOPMENT_PAIRS)
        reserved = slice(DEVELOPMENT_PAIRS, None)
        selected = openings[reserved if holdout else development]
        target.write_text("\n".join(selected) + "\n")
    lines = target.read_text().splitlines()
    if target.suffix == ".epd":
        count = sum(bool(line.strip()) and not line.startswith("#") for line in lines)
    else:
        count = sum(line.startswith("[Event ") for line in lines)
    return target, count


def fastchess_options(options: MatchOptions, book: Path) -> list[str]:
    network = [f"args=--eval-file {NETWORK}"] if options.candidate_net else []
    arguments = [
        *("-engine", "cmd=./candidate", "name=Candidate", *network),
        *("-engine", "cmd=./baseline", "name=Baseline"),
        *("-each", PRESETS[options.preset]),
        *("-openings", f"file={book.name}", f"format={book.suffix[1:]}"),
        "order=random",
        *("-srand", str(options.seed)),
        *("-rounds", str(options.pairs), "-repeat"),
        *("-report", "penta=true"),
        *("-concurrency", str(options.jobs)),
        *("-pgnout", "file=games.pgn", "notation=san"),
        *("nodes=true", "seldepth=true", "nps=true"),
        *("-config", "outname=match.json"),
    ]
    if options.sprt:
        low, high = BOUNDS[options.sprt]
        arguments += ["-sprt", f"elo0={low}", f"elo1={high}"]
        arguments += ["alpha=0.05", "beta=0.05", "model=normalized"]
    return arguments


def verify_network(directory: Path, fingerprint: str) -> None:
    names = Sides(baseline="requin", candidate=f"requin NNUE {fingerprint}")
    for side, name in names:
        args = ["--eval-file", NETWORK] if side == "candidate" else []
        text = subprocess.check_output(
            [directory / side, *args],
            cwd=directory,
            env=engine_env(),
            input="uci\nisready\nquit\n",
            text=True,
            timeout=15,
        )
        (directory / f"{side}.uci").write_text(text)
        if not {f"id name {name}", "uciok", "readyok"}.issubset(text.splitlines()):
            raise SystemExit(f"{side} did not confirm expected evaluator")


def freeze_network(source: Path, directory: Path) -> str:
    target = directory / NETWORK
    shutil.copyfile(source, target)
    return hashlib.blake2b(target.read_bytes(), digest_size=32).hexdigest()


def book_name(options: MatchOptions) -> str:
    if options.book:
        return str(options.book)
    return "holdout" if options.holdout else "development"


def prepare(
    options: MatchOptions, fastchess: Path, *, checks: bool = False
) -> Manifest:
    commits = Sides(
        baseline=resolve(options.base), candidate=resolve(options.candidate)
    )
    if commits.baseline == commits.candidate:
        raise SystemExit("Both revisions resolve to the same commit.")
    if options.candidate_net and not options.candidate_net.is_file():
        raise SystemExit("Missing candidate network")
    directory = options.directory.resolve()
    if directory.exists():
        raise SystemExit(
            f"{directory} already exists. Choose a new directory or resume."
        )
    directory.mkdir(parents=True)
    book, count = prepare_book(directory, options.book, holdout=options.holdout)
    if options.pairs > count:
        raise SystemExit(
            f"Requested {options.pairs} pairs but found only {count} openings."
        )
    files = ["baseline", "candidate", book.name]
    fingerprint = None
    if options.candidate_net:
        fingerprint = freeze_network(options.candidate_net, directory)
        files.append(NETWORK)
    for side, commit in commits:
        print(f"Building {side}: {commit}", flush=True)
        build(commit, directory, side, checks=checks)
    if fingerprint:
        verify_network(directory, fingerprint)
    manifest = Manifest(
        created=datetime.now(UTC),
        commits=commits,
        preset=options.preset,
        book=book_name(options),
        host=platform.platform(),
        architecture=platform.machine(),
        cpus=os.cpu_count(),
        ocamlopt=output("ocamlopt", "-version"),
        dune=output("dune", "--version"),
        fastchess=output(fastchess, "-version"),
        fastchess_sha256=digest(fastchess),
        sha256={name: digest(directory / name) for name in files},
        network_blake2b=fingerprint,
        options=fastchess_options(options, book),
    )
    (directory / "manifest.json").write_text(manifest.to_json() + "\n")
    return manifest


def check(
    options: RunOptions, manifest: Manifest, cases: Sequence[tactics.Case]
) -> Report:
    directory = options.directory.resolve()
    return Report(
        created=manifest.created,
        commits=manifest.commits,
        preset=options.preset,
        sprt=options.sprt,
        suite=options.suite,
        tests="passed",
        perft_depth=PERFT_DEPTH,
        benchmark=benchmark(
            directory, options.repeats, fingerprint=manifest.network_blake2b
        ),
        tactics=tactics.compare(
            directory,
            cases,
            options.limit(),
            candidate_net=directory / NETWORK if options.candidate_net else None,
        ),
        match=PendingMatch(status="pending"),
    )


def require_unchanged(directory: Path, hashes: dict[str, str], since: str) -> None:
    for name, checksum in hashes.items():
        if not (directory / name).is_file() or digest(directory / name) != checksum:
            raise SystemExit(f"{name} changed since the match {since}.")


def resume(directory: Path, fastchess: Path) -> list[str]:
    checkpoint = directory / "resume.json"
    if not checkpoint.is_file():
        raise SystemExit("No resumable match. Stop a running match with Ctrl-C first.")
    saved = CHECKPOINT.validate_json(checkpoint.read_bytes())
    if ("games.pgn" in saved) != (directory / "games.pgn").exists():
        raise SystemExit("games.pgn changed since the match stopped.")
    require_unchanged(directory, saved, "stopped")
    manifest = Manifest.model_validate_json((directory / "manifest.json").read_bytes())
    if digest(fastchess) != manifest.fastchess_sha256:
        raise SystemExit("Fastchess binary changed since the match started.")
    require_unchanged(directory, manifest.sha256, "started")
    if manifest.network_blake2b:
        verify_network(directory.resolve(), manifest.network_blake2b)
    return ["-config", "file=match.json", "stats=true"]


def read_result(events: Path) -> TournamentFinished:
    with events.open() as stream:
        tail = deque(stream, maxlen=1)
    try:
        return TournamentFinished.model_validate_json(tail.pop() if tail else "")
    except ValidationError as error:
        raise SystemExit("No final tournament event. Check the match log.") from error


def read_statistics(directory: Path) -> Statistics | None:
    state = FastchessState.model_validate_json((directory / "match.json").read_bytes())
    return state.stats.get("Candidate vs Baseline")


def finish(directory: Path, events: str) -> None:
    result = read_result(directory / events)
    checkpoint = directory / "resume.json"
    if result.resumable:
        names = ("match.json", "manifest.json", "games.pgn")
        saved = [name for name in names if (directory / name).is_file()]
        hashes = {name: digest(directory / name) for name in saved}
        checkpoint.write_bytes(CHECKPOINT.dump_json(hashes, indent=2) + b"\n")
    else:
        checkpoint.unlink(missing_ok=True)
    report_path = directory / "report.json"
    if not report_path.exists():
        return
    report = Report.model_validate_json(report_path.read_bytes())
    statistics = read_statistics(directory)
    match = UnscoredMatch(status=result.reason, resumable=result.resumable)
    if statistics:
        match = ScoredMatch.model_validate(dict(match) | dict(statistics))
    save_report(directory, report.model_copy(update={"match": match}))


def run(directory: Path, fastchess: Path, arguments: Sequence[str]) -> int:
    session = datetime.now(UTC).strftime("%Y%m%dT%H%M%S%fZ")
    events = f"events-{session}.jsonl"
    with (
        (directory / f"match-{session}.log").open("x") as log,
        subprocess.Popen(
            [fastchess, *arguments, "-events", f"file={events}"],
            cwd=directory,
            env=engine_env(),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            start_new_session=True,
        ) as process,
    ):

        def stop(_signal: int, _frame: FrameType | None) -> None:
            process.send_signal(signal.SIGINT)

        previous = {
            number: signal.signal(number, stop)
            for number in (signal.SIGINT, signal.SIGTERM)
        }
        try:
            stream: IO[str] | None = process.stdout
            assert stream
            for line in stream:
                print(line, end="", flush=True)
                log.write(line)
                log.flush()
            code = process.wait()
        finally:
            for number, handler in previous.items():
                signal.signal(number, handler)
    if (directory / events).is_file():
        finish(directory, events)
    elif code == 0:
        raise SystemExit("Missing Fastchess events. Check the Fastchess version.")
    return code


def history_row(name: str, report: Report) -> str:
    match, scores, benchmark = report.match, report.tactics, report.benchmark
    points = "?-?-?"
    if isinstance(match, ScoredMatch):
        points = f"{match.wins}-{match.losses}-{match.draws}"
    changes = (
        report.commits.map(lambda commit: commit[:9]),
        scores.solved.map(lambda solved: f"{solved}/{scores.positions}"),
        benchmark.map(lambda timing: f"{timing.median_seconds:.4f}"),
    )
    commits, solved, seconds = (
        f"{sides.baseline} -> {sides.candidate}" for sides in changes
    )
    return " | ".join(
        [
            name,
            commits,
            f"{report.suite} {scores.limit}",
            solved,
            seconds,
            f"{report.preset} {match.status}",
            points,
        ]
    )


def history(directory: Path) -> None:
    reports = [
        (path.parent.name, Report.model_validate_json(path.read_bytes()))
        for path in directory.glob("*/report.json")
    ]
    print(
        "Run | baseline -> candidate | suite/limit | solved | CPU median (s) | match | W-L-D"
    )
    for name, report in sorted(reports, key=lambda item: item[1].created):
        print(history_row(name, report))


def launch(options: StartOptions | RunOptions, fastchess: Path) -> list[str]:
    if isinstance(options, StartOptions):
        return prepare(options, fastchess).options
    cases = tactics.load(options.suite)
    manifest = prepare(options, fastchess, checks=True)
    save_report(options.directory, check(options, manifest, cases))
    return manifest.options


def argument_parser() -> argparse.ArgumentParser:
    positive = tactics.positive
    parser = argparse.ArgumentParser(
        description="Run paired Fastchess matches between OxRequin revisions."
    )
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("history").add_argument("directory", type=Path)
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("directory", type=Path)
    common.add_argument("--fastchess", default="fastchess")
    commands.add_parser("resume", parents=[common])
    start = argparse.ArgumentParser(add_help=False, parents=[common])
    start.add_argument("--base", required=True)
    start.add_argument("--candidate", default="HEAD")
    start.add_argument("--candidate-net", type=Path)
    start.add_argument("--preset", choices=PRESETS, default="smoke")
    start.add_argument("--pairs", type=positive, default=4)
    start.add_argument("--jobs", type=positive, default=2)
    start.add_argument("--seed", type=positive, default=126)
    books = start.add_mutually_exclusive_group()
    books.add_argument(
        "--book",
        type=Path,
        help="Use a PGN or EPD instead of the 1,500-position development book.",
    )
    books.add_argument(
        "--holdout", action="store_true", help="Use the 500-position confirmation set."
    )
    start.add_argument("--sprt", choices=BOUNDS)
    commands.add_parser("start", parents=[start])
    pipeline = commands.add_parser("run", parents=[start])
    pipeline.add_argument("--repeats", type=positive, default=3)
    tactics.add_suite_arguments(pipeline)
    return parser


def main() -> None:
    parser = argument_parser()
    options = OPTIONS.validate_python(vars(parser.parse_args()))
    if isinstance(options, HistoryOptions):
        history(options.directory)
        return
    binary = shutil.which(options.fastchess)
    if not binary:
        parser.error("Install Fastchess or supply --fastchess PATH.")
    fastchess = Path(binary).resolve()
    arguments: list[str] = []
    if not isinstance(options, ResumeOptions):
        if options.book and options.book.suffix.lower() not in (".pgn", ".epd"):
            parser.error("Use a PGN or EPD opening book.")
        if options.sprt and options.preset not in ("stc", "ltc"):
            parser.error("SPRT requires --preset stc or ltc.")
        arguments = launch(options, fastchess)
    with (options.directory / "manifest.json").open() as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.error("This match is already running.")
        if isinstance(options, ResumeOptions):
            arguments = resume(options.directory, fastchess)
        raise SystemExit(run(options.directory, fastchess, arguments))


if __name__ == "__main__":
    main()
