# /// script
# requires-python = ">=3.12"
# dependencies = ["pydantic==2.*"]
# ///
import argparse
import statistics
import subprocess
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

from records import Record


class Options(Record):
    before: str
    after: str
    output: Path
    rule50: bool


@dataclass(frozen=True, kw_only=True)
class Case:
    name: str
    depth: int
    requested_depth: int
    rule50: int
    best: str
    score: int
    nodes: int


@dataclass(frozen=True, kw_only=True)
class Bench:
    cases: list[Case]
    seconds: float


def read_case(line: str) -> Case:
    name, *fields = line.split()
    values = dict(field.split("=", 1) for field in fields)
    return Case(
        name=name,
        depth=int(values["depth"]),
        requested_depth=int(values["requested_depth"]),
        rule50=int(values["rule50"]),
        best=values["best"],
        score=int(values["score"]),
        nodes=int(values["nodes"]),
    )


def read_bench(path: Path) -> Bench:
    lines = path.read_text().splitlines()
    cases = [read_case(line) for line in lines if " requested_depth=" in line]
    totals = [line for line in lines if line.startswith("total nodes=")]
    seconds = float(totals[-1].split("total_time=")[1]) if totals else 0
    if not cases or seconds <= 0:
        raise ValueError(f"Incomplete benchmark in {path}")
    return Bench(cases=cases, seconds=seconds)


def run(
    binary: str | Path,
    args: Sequence[str],
    output: Path,
    *,
    env: Mapping[str, str] | None = None,
) -> Bench:
    output.write_text(subprocess.check_output([binary, *args], text=True, env=env))
    return read_bench(output)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("before")
    parser.add_argument("after")
    parser.add_argument("output", type=Path)
    parser.add_argument("--rule50", action="store_true")
    options = Options.model_validate(vars(parser.parse_args()))
    options.output.mkdir(parents=True)
    args = ["rule50"] if options.rule50 else []
    builds = [("before", options.before), ("after", options.after)]
    times: dict[str, list[float]] = {"before": [], "after": []}
    reference: list[Case] = []
    for i in range(6):
        for label, binary in builds:
            path = options.output / f"{label}-{i + 1}.txt"
            bench = run(binary, args, path)
            reference = reference or bench.cases
            if bench.cases != reference:
                raise SystemExit(f"Search mismatch: compare {path} with before-1.txt")
            times[label].append(bench.seconds)
        builds.reverse()
    print(f"All {len(reference)} cases matched in every run.")
    for label, samples in times.items():
        print(
            f"{label}: median {statistics.median(samples):.6f} s "
            f"({min(samples):.6f} to {max(samples):.6f} s)"
        )


if __name__ == "__main__":
    main()
