import argparse
import fcntl
import hashlib
import json
import os
import platform
import shutil
import signal
import subprocess
import tempfile
from collections import deque
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PRESETS = {
    "smoke": "tc=2+0.02",
    "stc": "tc=5+0.05",
    "ltc": "tc=30+0.3",
    "depth": "depth=10",
}
BOUNDS = {"gain": (0, 5), "non-regression": (-5, 0)}


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as source:
        while chunk := source.read(1024 * 1024):
            checksum.update(chunk)
    return checksum.hexdigest()


def resolve(ref):
    return output("git", "rev-parse", "--verify", "--end-of-options", ref + "^{commit}")


def build(commit, target):
    with tempfile.TemporaryDirectory() as tmp:
        archive = subprocess.check_output(["git", "archive", commit], cwd=ROOT)
        subprocess.run(["tar", "-xf", "-"], input=archive, cwd=tmp, check=True)
        subprocess.run(
            ["dune", "build", "--root", ".", "--profile", "release", "bin/main.exe"],
            cwd=tmp,
            check=True,
        )
        shutil.copy2(Path(tmp) / "_build/default/bin/main.exe", target)


def prepare_book(directory, book):
    if book:
        target = directory / ("book" + book.suffix.lower())
        shutil.copyfile(book, target)
    else:
        target = directory / "book.pgn"
        openings = (ROOT / "bin/openings.txt").read_text().splitlines()
        target.write_text(
            "".join(
                f'[Event "OxRequin"]\n[Result "*"]\n\n{moves} *\n\n'
                for moves in openings
            )
        )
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


def prepare(args, fastchess):
    commits = {"baseline": resolve(args.base), "candidate": resolve(args.candidate)}
    if commits["baseline"] == commits["candidate"]:
        raise SystemExit("Both revisions resolve to the same commit.")
    directory = args.directory.resolve()
    if directory.exists():
        raise SystemExit(
            f"{directory} already exists. Choose a new directory or resume."
        )
    directory.mkdir(parents=True, exist_ok=False)
    book, count = prepare_book(directory, args.book)
    if args.pairs > count:
        raise SystemExit(
            f"Requested {args.pairs} pairs but found only {count} openings."
        )
    for name, commit in commits.items():
        print(f"Building {name}: {commit}", flush=True)
        build(commit, directory / name)
    manifest = {
        "created": datetime.now(timezone.utc).isoformat(),
        "commits": commits,
        "preset": args.preset,
        "host": platform.platform(),
        "architecture": platform.machine(),
        "cpus": os.cpu_count(),
        "ocamlopt": output("ocamlopt", "-version"),
        "dune": output("dune", "--version"),
        "fastchess": output(fastchess, "-version"),
        "fastchess_sha256": digest(fastchess),
        "sha256": {name: digest(directory / name) for name in [*commits, book.name]},
        "options": options(args, book),
    }
    (directory / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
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


def run(directory, fastchess, opts):
    session = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    events = f"events-{session}.jsonl"
    cmd = [fastchess, *opts, "-events", f"file={events}"]
    with (
        (directory / f"match-{session}.log").open("x") as log,
        subprocess.Popen(
            cmd,
            cwd=directory,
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


def main():
    parser = argparse.ArgumentParser(
        description="Run paired OxRequin matches with Fastchess."
    )
    commands = parser.add_subparsers(dest="action", required=True)
    start = commands.add_parser("start")
    for p in [start, commands.add_parser("resume")]:
        p.add_argument("directory", type=Path)
        p.add_argument("--fastchess", default="fastchess")
    start.add_argument("--base", required=True)
    start.add_argument("--candidate", default="HEAD")
    start.add_argument("--preset", choices=PRESETS, default="smoke")
    start.add_argument("--pairs", type=positive, default=4)
    start.add_argument("--jobs", type=positive, default=2)
    start.add_argument("--seed", type=positive, default=126)
    start.add_argument("--book", type=Path)
    start.add_argument("--sprt", choices=BOUNDS)
    args = parser.parse_args()
    binary = shutil.which(args.fastchess)
    if not binary:
        parser.error("Install Fastchess or supply --fastchess PATH.")
    fastchess = Path(binary).resolve()
    if args.action == "start":
        if args.book and args.book.suffix.lower() not in (".pgn", ".epd"):
            parser.error("Use a PGN or EPD opening book.")
        if args.sprt and (args.preset not in ("stc", "ltc") or not args.book):
            parser.error("SPRT requires --preset stc or ltc and --book.")
        opts = prepare(args, fastchess)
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
