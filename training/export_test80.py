import argparse
import copy
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

import numpy as np
import torch
from interpolate import interpolate
from label import digest
from model import Model
from network import CENTIPAWN_SCALE, accumulator_bound, load
from numpy.typing import NDArray
from report import probability


def read_model(path: Path) -> Model:
    state = torch.load(path, map_location="cpu", weights_only=True)
    model = Model(len(state["hidden.bias"]), squared=True, phased=True)
    model.load_state_dict(state)
    return model


def write(model: Model, path: Path, multiplier: float) -> None:
    if not np.isfinite(multiplier) or multiplier <= 0:
        raise ValueError("expected a positive, finite multiplier")
    scaled = copy.deepcopy(model)
    with torch.no_grad():
        scaled.output.weight.mul_(multiplier)
        scaled.output.bias.mul_(multiplier)
    with TemporaryDirectory() as directory:
        phased = Path(directory) / "phased.nnue"
        scaled.save(phased)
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


def check_export(network: Path, engine: Path, fens: list[str]) -> None:
    np.testing.assert_array_equal(
        load(network).predict(fens), evaluate(engine, network, fens)
    )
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
    parser.add_argument("checkpoint", type=Path, help="model.pt from train_test80.py")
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

    model = read_model(args.checkpoint)
    if not args.samples:
        write(model, args.destination, args.multiplier)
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
            write(model, unit, 1.0)
            multiplier = fit_multiplier(evaluate(args.engine, unit, fens), target)

    write(model, args.destination, multiplier)
    net = load(args.destination)
    check_export(args.destination, args.engine, fens[:2048])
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
