import argparse
import fcntl
import hashlib
import json
import os
import platform
import shutil
import signal
import statistics
import subprocess
import tempfile
from collections import deque
from datetime import datetime, timezone
from pathlib import Path

import compare_bench
import tactics

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_BOOK = ROOT / "bin/balanced-2000.epd"
DEVELOPMENT_PAIRS = 1500
PRESETS = {
    "smoke": "tc=2+0.02",
    "stc": "tc=5+0.05",
    "ltc": "tc=30+0.3",
    "depth": "depth=10",
}
BOUNDS = {"gain": (0, 5), "non-regression": (-5, 0)}


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def engine_env():
    return {k: v for k, v in os.environ.items() if k != "OXREQUIN_EVAL_FILE"}


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as source:
        while chunk := source.read(1024 * 1024):
            checksum.update(chunk)
    return checksum.hexdigest()


def resolve(ref):
    return output("git", "rev-parse", "--verify", "--end-of-options", ref + "^{commit}")


def build(commit, target, *, checks=False):
    with tempfile.TemporaryDirectory() as tmp:
        archive = subprocess.check_output(["git", "archive", commit], cwd=ROOT)
        subprocess.run(["tar", "-xf", "-"], input=archive, cwd=tmp, check=True)
        targets = ["bin/main.exe"]
        if checks:
            targets.append("bin/bench.exe")
            if target.name == "candidate":
                targets.append("bin/perft.exe")
                subprocess.run(["dune", "runtest", "--root", "."], cwd=tmp, check=True)
        subprocess.run(
            ["dune", "build", "--root", ".", "--profile", "release", *targets],
            cwd=tmp,
            check=True,
        )
        shutil.copy2(Path(tmp) / "_build/default/bin/main.exe", target)
        if checks:
            binaries = Path(tmp) / "_build/default/bin"
            shutil.copy2(binaries / "bench.exe", target.with_suffix(".bench"))
            if target.name == "candidate":
                with (target.parent / "perft.txt").open("w") as log:
                    subprocess.run(
                        [binaries / "perft.exe", "suite", "4"], stdout=log, check=True
                    )


def benchmark(directory, repeats, *, fingerprint=None):
    env = engine_env()
    samples = {"baseline": [], "candidate": []}
    cases = {}
    for i in range(repeats):
        for name in reversed(samples) if i % 2 else samples:
            log = directory / f"{name}-{i}.txt"
            args = []
            if fingerprint and name == "candidate":
                args = ["--eval-file", str(directory / "candidate.nnue")]
            rows, elapsed = compare_bench.run(
                directory / f"{name}.bench", args, log, env=env
            )
            if args and not log.read_text().startswith(f"EvalFile {fingerprint}\n"):
                raise ValueError("Candidate benchmark did not confirm the network")
            if rows != cases.setdefault(name, rows):
                raise ValueError(f"Inconsistent benchmark for {name}")
            samples[name].append(elapsed)
    if [n for n, _ in cases["baseline"]] != [n for n, _ in cases["candidate"]]:
        raise ValueError("Benchmark suites differ")
    return {
        k: {
            "median_seconds": statistics.median(v),
            "samples": v,
            "nodes": sum(int(row["nodes"]) for _, row in cases[k]),
        }
        for k, v in samples.items()
    }


def save_report(directory, report):
    data = json.dumps(report, indent=2)
    (directory / "report.json").write_text(data + "\n")
    print(data, flush=True)


def prepare_book(directory, book, *, holdout):
    if book:
        target = directory / ("book" + book.suffix.lower())
        shutil.copyfile(book, target)
    else:
        target = directory / "book.epd"
        openings = DEFAULT_BOOK.read_text().splitlines()
        selected = openings[DEVELOPMENT_PAIRS:] if holdout else openings[:DEVELOPMENT_PAIRS]
        target.write_text("\n".join(selected) + "\n")
    if target.suffix == ".epd":
        count = sum(
            bool(line.strip()) and not line.startswith("#")
            for line in target.read_text().splitlines()
        )
    else:
        count = sum(
            line.startswith("[Event ") for line in target.read_text().splitlines()
        )
    return target, count


def options(args, book):
    opts = [
        "-engine",
        "cmd=./candidate",
        "name=Candidate",
        *(["args=--eval-file candidate.nnue"] if args.candidate_net else []),
        "-engine",
        "cmd=./baseline",
        "name=Baseline",
        "-each",
        PRESETS[args.preset],
        "-openings",
        f"file={book.name}",
        f"format={book.suffix[1:]}",
        "order=random",
        "-srand",
        str(args.seed),
        "-rounds",
        str(args.pairs),
        "-repeat",
        "-report",
        "penta=true",
        "-concurrency",
        str(args.jobs),
        "-pgnout",
        "file=games.pgn",
        "notation=san",
        "nodes=true",
        "seldepth=true",
        "nps=true",
        "-config",
        "outname=match.json",
    ]
    if args.sprt:
        lo, hi = BOUNDS[args.sprt]
        opts += [
            "-sprt",
            f"elo0={lo}",
            f"elo1={hi}",
            "alpha=0.05",
            "beta=0.05",
            "model=normalized",
        ]
    return opts


def verify_network(directory, fingerprint):
    env = engine_env()
    for name in ("candidate", "baseline"):
        command = [directory / name]
        identity = "id name requin"
        if name == "candidate":
            command.extend(["--eval-file", "candidate.nnue"])
            identity += f" NNUE {fingerprint}"
        text = subprocess.check_output(
            command,
            cwd=directory,
            env=env,
            input="uci\nisready\nquit\n",
            text=True,
            timeout=15,
        )
        (directory / f"{name}.uci").write_text(text)
        if not {identity, "uciok", "readyok"}.issubset(text.splitlines()):
            raise SystemExit(f"{name} did not confirm expected evaluator")


def prepare(args, fastchess, *, checks=False):
    commits = {"baseline": resolve(args.base), "candidate": resolve(args.candidate)}
    if commits["baseline"] == commits["candidate"]:
        raise SystemExit("Both revisions resolve to the same commit.")
    if args.candidate_net and not args.candidate_net.is_file():
        raise SystemExit("Missing candidate network")
    directory = args.directory.resolve()
    if directory.exists():
        raise SystemExit(
            f"{directory} already exists. Choose a new directory or resume."
        )
    directory.mkdir(parents=True, exist_ok=False)
    book, count = prepare_book(directory, args.book, holdout=args.holdout)
    if args.pairs > count:
        raise SystemExit(
            f"Requested {args.pairs} pairs but found only {count} openings."
        )
    files = [*commits, book.name]
    fingerprint = None
    network_path = None
    if args.candidate_net:
        network_path = directory / "candidate.nnue"
        shutil.copyfile(args.candidate_net, network_path)
        files.append(network_path.name)
        fingerprint = hashlib.blake2b(
            network_path.read_bytes(), digest_size=32
        ).hexdigest()
    for name, commit in commits.items():
        print(f"Building {name}: {commit}", flush=True)
        build(commit, directory / name, checks=checks)
    if fingerprint:
        verify_network(directory, fingerprint)
    manifest = {
        "created": datetime.now(timezone.utc).isoformat(),
        "commits": commits,
        "preset": args.preset,
        "book": str(args.book) if args.book else ("holdout" if args.holdout else "development"),
        "host": platform.platform(),
        "architecture": platform.machine(),
        "cpus": os.cpu_count(),
        "ocamlopt": output("ocamlopt", "-version"),
        "dune": output("dune", "--version"),
        "fastchess": output(fastchess, "-version"),
        "fastchess_sha256": digest(fastchess),
        "sha256": {name: digest(directory / name) for name in files},
        "network_blake2b": fingerprint,
        "options": options(args, book),
    }
    (directory / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    if checks:
        report = {
            "created": manifest["created"],
            "commits": commits,
            "preset": args.preset,
            "sprt": args.sprt,
            "suite": args.suite,
            "tests": "passed",
            "perft_depth": 4,
            "benchmark": benchmark(directory, args.repeats, fingerprint=fingerprint),
            "tactics": tactics.compare(
                directory,
                args.cases,
                args.depth,
                args.movetime,
                candidate_net=network_path,
                env=engine_env(),
            ),
            "match": {"status": "pending"},
        }
        save_report(directory, report)
    return manifest["options"]


def resume(directory, fastchess):
    checkpoint = directory / "resume.json"
    if not checkpoint.is_file():
        raise SystemExit("No resumable match. Stop a running match with Ctrl-C first.")
    saved = json.loads(checkpoint.read_text())
    if ("games.pgn" in saved) != (directory / "games.pgn").exists():
        raise SystemExit("games.pgn changed since the match stopped.")
    for name, checksum in saved.items():
        if not (directory / name).is_file() or digest(directory / name) != checksum:
            raise SystemExit(f"{name} changed since the match stopped.")
    manifest = json.loads((directory / "manifest.json").read_text())
    if digest(fastchess) != manifest["fastchess_sha256"]:
        raise SystemExit("Fastchess binary changed since the match started.")
    for name, checksum in manifest["sha256"].items():
        if not (directory / name).is_file() or digest(directory / name) != checksum:
            raise SystemExit(f"{name} changed since the match started.")
    if fingerprint := manifest.get("network_blake2b"):
        verify_network(directory.resolve(), fingerprint)
    return ["-config", "file=match.json", "stats=true"]


def finish(directory, events):
    with (directory / events).open() as stream:
        tail = deque(stream, maxlen=1)
    result = json.loads(tail[0]) if tail else {}
    if result.get("event") != "tournament_finished":
        raise SystemExit("No final tournament event. Check the match log.")
    if result["resumable"]:
        files = ["match.json", "manifest.json", "games.pgn"]
        hashes = {
            name: digest(directory / name)
            for name in files
            if (directory / name).is_file()
        }
        (directory / "resume.json").write_text(json.dumps(hashes, indent=2) + "\n")
    else:
        (directory / "resume.json").unlink(missing_ok=True)
    report_path = directory / "report.json"
    if report_path.exists():
        report = json.loads(report_path.read_text())
        match = json.loads((directory / "match.json").read_text())
        stats = match.get("stats", {}).get("Candidate vs Baseline", {})
        report["match"] = {
            "status": result["reason"],
            "resumable": result["resumable"],
            **stats,
        }
        save_report(directory, report)


def run(directory, fastchess, opts):
    session = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    events = f"events-{session}.jsonl"
    cmd = [fastchess, *opts, "-events", f"file={events}"]
    with (
        (directory / f"match-{session}.log").open("x") as log,
        subprocess.Popen(
            cmd,
            cwd=directory,
            env=engine_env(),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            start_new_session=True,
        ) as process,
    ):

        def stop(signum, frame):
            process.send_signal(signal.SIGINT)

        previous = {
            sig: signal.signal(sig, stop) for sig in (signal.SIGINT, signal.SIGTERM)
        }
        try:
            for line in process.stdout:
                print(line, end="", flush=True)
                log.write(line)
                log.flush()
            code = process.wait()
        finally:
            for sig, handler in previous.items():
                signal.signal(sig, handler)
    if (directory / events).is_file():
        finish(directory, events)
    elif code == 0:
        raise SystemExit("Missing Fastchess events. Check the Fastchess version.")
    return code


def positive(value):
    n = int(value)
    if n <= 0:
        raise argparse.ArgumentTypeError("must be positive")
    return n


def history(directory):
    reports = [
        (p.parent.name, json.loads(p.read_text()))
        for p in directory.glob("*/report.json")
    ]
    print(
        "Run | baseline -> candidate | suite/limit | solved | CPU median (s) | match | W-L-D"
    )
    for name, report in sorted(reports, key=lambda item: item[1]["created"]):
        match = report["match"]
        scores = report["tactics"]
        labels = ("baseline", "candidate")
        print(
            " | ".join(
                [
                    name,
                    " -> ".join(report["commits"][k][:9] for k in labels),
                    f"{report.get('suite', 'all')} {scores['limit']}",
                    " -> ".join(
                        f"{scores['solved'][k]}/{scores['positions']}" for k in labels
                    ),
                    " -> ".join(
                        f"{report['benchmark'][k]['median_seconds']:.4f}"
                        for k in labels
                    ),
                    f"{report['preset']} {match['status']}",
                    "-".join(
                        str(match.get(k, "?")) for k in ("wins", "losses", "draws")
                    ),
                ]
            )
        )


def main():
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
    tactics.arguments(pipeline, positive)
    args = parser.parse_args()
    if args.action == "history":
        history(args.directory)
        return
    binary = shutil.which(args.fastchess)
    if not binary:
        parser.error("Install Fastchess or supply --fastchess PATH.")
    fastchess = Path(binary).resolve()
    if args.action in ("start", "run"):
        if args.book and args.book.suffix.lower() not in (".pgn", ".epd"):
            parser.error("Use a PGN or EPD opening book.")
        if args.sprt and args.preset not in ("stc", "ltc"):
            parser.error("SPRT requires --preset stc or ltc.")
        if args.action == "run":
            args.cases = tactics.load(args.suite)
        opts = prepare(args, fastchess, checks=args.action == "run")
    with (args.directory / "manifest.json").open() as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.error("This match is already running.")
        if args.action == "resume":
            opts = resume(args.directory, fastchess)
        raise SystemExit(run(args.directory, fastchess, opts))


if __name__ == "__main__":
    main()
