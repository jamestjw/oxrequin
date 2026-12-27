import argparse
import statistics
import subprocess
from pathlib import Path

FIELDS = ("depth", "requested_depth", "rule50", "best", "score", "nodes")


def run(binary, args, output, *, env=None):
    text = subprocess.check_output([binary, *args], text=True, env=env)
    output.write_text(text)
    cases = []
    elapsed = None
    for line in text.splitlines():
        if " requested_depth=" in line:
            name, *fields = line.split()
            values = dict(field.split("=", 1) for field in fields)
            cases.append((name, {key: values[key] for key in FIELDS}))
        elif line.startswith("total nodes="):
            elapsed = float(line.split("total_time=")[1])
    if not cases or elapsed is None or elapsed <= 0:
        raise ValueError(f"Incomplete benchmark in {output}")
    return cases, elapsed


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("before")
    parser.add_argument("after")
    parser.add_argument("output", type=Path)
    parser.add_argument("--rule50", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True)
    bench_args = ["rule50"] if args.rule50 else []
    builds = [("before", args.before), ("after", args.after)]
    times = {"before": [], "after": []}
    reference = None
    for i in range(6):
        for label, binary in builds:
            path = args.output / f"{label}-{i + 1}.txt"
            cases, elapsed = run(binary, bench_args, path)
            if reference is None:
                reference = cases
            if cases != reference:
                raise SystemExit(f"Search mismatch: compare {path} with before-1.txt")
            times[label].append(elapsed)
        builds.reverse()
    print(f"All {len(reference)} cases matched in every run.")
    for label, samples in times.items():
        print(
            f"{label}: median {statistics.median(samples):.6f} s "
            f"({min(samples):.6f} to {max(samples):.6f} s)"
        )


if __name__ == "__main__":
    main()
