import argparse
import subprocess
from dataclasses import dataclass
from pathlib import Path
from tempfile import TemporaryDirectory

import numpy as np
from interpolate import interpolate
from label import digest
from network import (
    BUCKETS,
    CENTIPAWN_SCALE,
    INPUTS,
    WIDTHS,
    accumulator_bound,
    export,
    features,
    load,
    phase,
    reverse,
)
from numpy.typing import NDArray
from report import probability


@dataclass(frozen=True)
class Checkpoint:
    weights: NDArray[np.float64]
    hidden_bias: NDArray[np.float64]
    output: NDArray[np.float64]
    bias: NDArray[np.float64]

    @classmethod
    def read(cls, path: Path) -> "Checkpoint":
        rows = INPUTS + 1 + 2 * BUCKETS
        width, remainder = divmod(path.stat().st_size - 4 * BUCKETS, 4 * rows)
        if remainder or width not in WIDTHS:
            raise ValueError("wrong Bullet checkpoint length")
        raw = np.fromfile(path, dtype="<f4").astype(np.float64)
        if not np.isfinite(raw).all():
            raise ValueError("non-finite checkpoint weights")
        weights, hidden_bias, output, bias = np.split(
            raw, np.array([INPUTS, INPUTS + 1, rows]) * width
        )
        return cls(
            weights=weights.reshape(INPUTS, width),
            hidden_bias=hidden_bias,
            output=output.reshape(2 * width, BUCKETS).T,
            bias=bias,
        )

    def predict(self, fen: str) -> float:
        us = np.array(features(fen))
        bucket = phase(len(us))
        indices = np.stack([us, reverse(us)])
        hidden = self.weights[indices].sum(axis=1) + self.hidden_bias
        active = hidden.clip(0, 1).ravel() ** 2
        return float(active @ self.output[bucket] + self.bias[bucket])

    def write(self, path: Path, multiplier: float) -> None:
        if not np.isfinite(multiplier) or multiplier <= 0:
            raise ValueError("expected a positive, finite multiplier")
        with TemporaryDirectory() as directory:
            phased = Path(directory) / "phased.nnue"
            export(
                phased,
                self.weights,
                self.hidden_bias,
                self.output * multiplier,
                self.bias * multiplier,
                squared=True,
                phased=True,
            )
            interpolate(phased, path)


def evaluate(engine: Path, network: Path, fens: list[str]) -> NDArray[np.float64]:
    scores = subprocess.run(
        [engine, "--eval-file", network],
        input="\n".join(fens) + "\n",
        text=True,
        stdout=subprocess.PIPE,
        check=True,
    ).stdout.splitlines()
    if len(scores) != len(fens):
        raise ValueError("wrong number of engine scores")
    return np.array([int(score) for score in scores], dtype=np.float64)


def fit_multiplier(unit: NDArray[np.float64], target_std: float) -> float:
    lo, hi = 0.0, 8.0
    if not 0 < target_std < probability(unit * hi).std():
        raise ValueError("cannot match validation spread")
    mid = 0.0
    for _ in range(40):
        mid = (lo + hi) / 2
        if probability(unit * mid).std() < target_std:
            lo = mid
        else:
            hi = mid
    return mid


def check_export(
    model: Checkpoint, scores: Path, fens: list[str], path: Path, engine: Path
) -> None:
    if len(fens) != 2048:
        raise ValueError("expected 2,048 validation positions for verification")
    bullet = np.loadtxt(scores)
    if bullet.shape != (len(fens),) or not np.isfinite(bullet).all():
        raise ValueError("expected one finite Bullet score per position")
    reference = np.array([model.predict(fen) for fen in fens])
    np.testing.assert_allclose(bullet, reference, atol=0.00005, rtol=0.000005)
    np.testing.assert_array_equal(
        load(path).predict(fens), evaluate(engine, path, fens)
    )
    print(f"Maximum float error: {np.max(abs(bullet - reference)):.6g}")
    print(f"Exact integer scores: {len(fens)}")


def report(directory: Path, engine: Path, network: Path) -> None:
    for split in ("test", "engine", "bots"):
        with (directory / f"{split}.tsv").open() as stream:
            rows = [line.rstrip().split("\t") for line in stream]
        if not rows:
            if split == "bots":
                continue
            raise ValueError(f"empty {split} split")
        fens = [row[0] for row in rows]
        labels = np.array([int(row[1]) for row in rows], dtype=np.float64)
        scores = evaluate(engine, network, fens)
        if split == "bots":
            print(f"Bot bias ({len(rows)}): {(scores - labels).mean():+.2f} cp")
        else:
            if split == "engine":
                labels *= CENTIPAWN_SCALE / 400
            mse = np.mean((probability(scores) - probability(labels)) ** 2)
            print(f"{split} MSE ({len(rows)}): {mse:.8f}")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("raw", type=Path, help="Bullet raw.bin checkpoint")
    parser.add_argument("destination", type=Path)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--multiplier", type=float, help="reuse an existing fit")
    source.add_argument("--december", type=Path, help="fit against this network")
    parser.add_argument("--samples", type=Path, help="directory of prepared TSV files")
    parser.add_argument(
        "--engine", type=Path, default=Path("_build/default/bin/eval_positions.exe")
    )
    args = parser.parse_args()
    if args.december and not args.samples:
        parser.error("--december requires --samples")

    model = Checkpoint.read(args.raw)
    if not args.samples:
        model.write(args.destination, args.multiplier)
        print(f"Export: {digest(args.destination)}")
        return

    multiplier = args.multiplier
    with (args.samples / "validation.tsv").open() as stream:
        fens = [line.split("\t")[0] for line in stream]
    target = None
    if args.december:
        target = float(probability(evaluate(args.engine, args.december, fens)).std())
        with TemporaryDirectory() as directory:
            unit = Path(directory) / "unit.nnue"
            model.write(unit, 1.0)
            multiplier = fit_multiplier(evaluate(args.engine, unit, fens), target)

    model.write(args.destination, multiplier)
    net = load(args.destination)
    check_export(
        model, args.raw.with_name("scores"), fens[:2048], args.destination, args.engine
    )
    if target is not None:
        actual = probability(evaluate(args.engine, args.destination, fens)).std()
        if abs(actual - target) >= 0.0001:
            raise ValueError("exported network does not match validation spread")
        print(f"Validation spread: December {target:.8f}, export {actual:.8f}")
        print(f"December: {digest(args.december)}")
        report(args.samples, args.engine, args.december)
    print(f"Export: {digest(args.destination)}")
    print(f"Multiplier: {multiplier}, accumulator scale: {net.accumulator_scale}")
    print(f"Accumulator bound: {accumulator_bound(net.weights, net.hidden_bias)}")
    report(args.samples, args.engine, args.destination)


if __name__ == "__main__":
    main()
