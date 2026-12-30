import argparse
import copy
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

import numpy as np
import torch
from model import Model
from network import CENTIPAWN_SCALE, accumulator_bound, interpolate, load
from numpy.typing import ArrayLike, NDArray
from pydantic import InstanceOf, TypeAdapter
from records import Record, digest, read_samples
from torch import Tensor

CHECKPOINT = TypeAdapter(dict[str, InstanceOf[Tensor]])


class Options(Record):
    checkpoint: Path
    destination: Path
    multiplier: float | None
    december: Path | None
    samples: Path | None
    engine: Path


def probability(cp: ArrayLike) -> NDArray[np.float64]:
    return 1 / (1 + np.exp(-np.asarray(cp, dtype=np.float64) / CENTIPAWN_SCALE))


def read_model(path: Path) -> Model:
    state = CHECKPOINT.validate_python(
        torch.load(path, map_location="cpu", weights_only=True)
    )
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
        samples = read_samples(directory / f"{split}.tsv")
        if not samples:
            if split == "bots":
                continue
            raise ValueError(f"empty {split} split")
        labels = np.array([sample.score for sample in samples], dtype=np.float64)
        scores = evaluate(engine, network, [sample.fen for sample in samples])
        if split == "bots":
            print(f"Bot bias ({len(samples)}): {(scores - labels).mean():+.2f} cp")
        else:
            if split == "engine":
                labels *= CENTIPAWN_SCALE / 400
            mse = np.mean((probability(scores) - probability(labels)) ** 2)
            print(f"{split} MSE ({len(samples)}): {mse:.8f}")


def spread(engine: Path, network: Path, fens: list[str]) -> float:
    return float(probability(evaluate(engine, network, fens)).std())


def fit_to(december: Path, model: Model, engine: Path, fens: list[str]) -> float:
    with TemporaryDirectory() as directory:
        unit = Path(directory) / "unit.nnue"
        write(model, unit, 1.0)
        scores = evaluate(engine, unit, fens)
    return fit_multiplier(scores, spread(engine, december, fens))


def check_spread(december: Path, network: Path, engine: Path, fens: list[str]) -> None:
    target = spread(engine, december, fens)
    actual = spread(engine, network, fens)
    if abs(actual - target) >= 0.0001:
        raise ValueError("exported network does not match validation spread")
    print(f"Validation spread: December {target:.8f}, export {actual:.8f}")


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
    options = Options.model_validate(vars(parser.parse_args()))
    samples, engine, december = options.samples, options.engine, options.december
    destination, multiplier = options.destination, options.multiplier
    fens: list[str] = []
    if samples:
        fens = [sample.fen for sample in read_samples(samples / "validation.tsv")]
    elif december:
        parser.error("--december requires --samples")

    model = read_model(options.checkpoint)
    if december:
        multiplier = fit_to(december, model, engine, fens)
    assert multiplier is not None
    write(model, destination, multiplier)
    if samples:
        check_export(destination, engine, fens[:2048])
        if december:
            check_spread(december, destination, engine, fens)
            print(f"December: {digest(december)}")
            report(samples, engine, december)
    print(f"Export: {digest(destination)}")
    if samples:
        net = load(destination)
        print(f"Multiplier: {multiplier}, accumulator scale: {net.accumulator_scale}")
        print(f"Accumulator bound: {accumulator_bound(net.weights, net.hidden_bias)}")
        report(samples, engine, destination)


if __name__ == "__main__":
    main()
