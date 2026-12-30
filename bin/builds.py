import hashlib
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

from records import Side

ROOT = Path(__file__).resolve().parents[1]
PERFT_DEPTH = 4


def output(*args: str | Path) -> str:
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def engine_env() -> dict[str, str]:
    return {k: v for k, v in os.environ.items() if k != "OXREQUIN_EVAL_FILE"}


def digest(path: Path) -> str:
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def resolve(ref: str) -> str:
    return output("git", "rev-parse", "--verify", "--end-of-options", ref + "^{commit}")


def build(commit: str, directory: Path, side: Side, *, checks: bool = False) -> None:
    verify = checks and side == "candidate"
    targets = ["bin/main.exe"]
    if checks:
        targets.append("bin/bench.exe")
    if verify:
        targets.append("bin/perft.exe")
    with tempfile.TemporaryDirectory() as tmp:
        archive = subprocess.check_output(["git", "archive", commit], cwd=ROOT)
        subprocess.run(["tar", "-xf", "-"], input=archive, cwd=tmp, check=True)
        if verify:
            subprocess.run(["dune", "runtest", "--root", "."], cwd=tmp, check=True)
        subprocess.run(
            ["dune", "build", "--root", ".", "--profile", "release", *targets],
            cwd=tmp,
            check=True,
        )
        binaries = Path(tmp) / "_build/default/bin"
        shutil.copy2(binaries / "main.exe", directory / side)
        if checks:
            shutil.copy2(binaries / "bench.exe", directory / f"{side}.bench")
        if verify:
            with (directory / "perft.txt").open("w") as log:
                subprocess.run(
                    [binaries / "perft.exe", "suite", str(PERFT_DEPTH)],
                    stdout=log,
                    check=True,
                )
