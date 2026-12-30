import argparse
import json
from collections.abc import Sequence
from pathlib import Path
from typing import NotRequired, TypedDict

import chess
import numpy as np
from label import Row, digest
from network import CENTIPAWN_SCALE, Network, load
from numpy.typing import ArrayLike, NDArray


class Group(TypedDict):
    positions: int
    classical: float
    calibrated: float
    integer: float
    difference_95: list[float]
    reference: NotRequired[float]


class Evaluation(TypedDict):
    games: int
    groups: dict[str, Group]
    difference: float
    difference_vs_calibrated_95: list[float]
    passed: bool
    difference_vs_reference_95: NotRequired[list[float]]


def probability(cp: ArrayLike) -> NDArray[np.float64]:
    return 1 / (1 + np.exp(-np.asarray(cp, dtype=np.float64) / CENTIPAWN_SCALE))


def fit_scale(rows: Sequence[Row]) -> float:
    training = [r for r in rows if r["split"] == "train"]
    if not training:
        raise ValueError("empty training split")
    classical = np.array([row["classical_cp"] for row in training])
    teacher = probability([row["cp"] for row in training])
    return min(
        (step / 40 for step in range(4, 161)),
        key=lambda scale: np.mean((probability(scale * classical) - teacher) ** 2),
    )


def interval(games: ArrayLike, differences: ArrayLike) -> list[float]:
    _, ids = np.unique(games, return_inverse=True)
    sizes = np.bincount(ids)
    sums = np.bincount(ids, weights=differences)
    rng = np.random.default_rng(126)
    samples: list[float] = []
    for _ in range(50):
        indices = rng.integers(len(sizes), size=(100, len(sizes)))
        samples.extend(sums[indices].sum(axis=1) / sizes[indices].sum(axis=1))
    return np.quantile(samples, [0.025, 0.975]).tolist()


def evaluate(
    rows: Sequence[Row],
    network: Network,
    scale: float,
    reference: Network | None = None,
) -> Evaluation:
    if not rows:
        raise ValueError("empty evaluation split")
    fens = [row["fen"] for row in rows]
    games = [row["game"] for row in rows]
    teacher = np.array([row["cp"] for row in rows])
    target = probability(teacher)
    classical = np.array([row["classical_cp"] for row in rows])
    prediction = probability(network.predict(fens))
    if prediction.shape != target.shape or not np.isfinite(prediction).all():
        raise ValueError("invalid network predictions")
    baseline = (probability(classical) - target) ** 2
    calibrated = (probability(scale * classical) - target) ** 2
    integer = (prediction - target) ** 2
    previous = None
    if reference is not None:
        previous = (probability(reference.predict(fens)) - target) ** 2
    delta = integer - baseline
    games = np.asarray(games)
    white = np.array([fen.split()[1] == "w" for fen in fens])
    pieces = np.array([chess.popcount(chess.Board(fen).occupied) for fen in fens])
    groups = {
        "all": np.ones(len(rows), dtype=bool),
        "white": white,
        "black": ~white,
        "teacher within 100 cp": np.abs(teacher) <= 100,
        "6-12 pieces": pieces <= 12,
        "13-24 pieces": (pieces > 12) & (pieces <= 24),
        "25-32 pieces": pieces > 24,
    }
    results: dict[str, Group] = {
        name: {
            "positions": int(mask.sum()),
            "classical": float(baseline[mask].mean()),
            "calibrated": float(calibrated[mask].mean()),
            "integer": float(integer[mask].mean()),
            "difference_95": interval(games[mask], delta[mask]),
        }
        for name, mask in groups.items()
        if mask.any()
    }
    report: Evaluation = {
        "games": len(set(games)),
        "groups": results,
        "difference": float(delta.mean()),
        "difference_vs_calibrated_95": interval(games, integer - calibrated),
        "passed": results["all"]["difference_95"][1] < 0,
    }
    if previous is not None:
        for name, group in results.items():
            group["reference"] = float(previous[groups[name]].mean())
        against_reference = interval(games, integer - previous)
        report["difference_vs_reference_95"] = against_reference
        report["passed"] = (
            report["passed"]
            and report["difference_vs_calibrated_95"][1] < 0
            and against_reference[1] < 0
        )
    return report


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("data", type=Path)
    parser.add_argument("network", type=Path)
    parser.add_argument(
        "--reference",
        type=Path,
        help="require gains over this network and calibrated classical too",
    )
    parser.add_argument("--validation-only", action="store_true")
    args = parser.parse_args()
    network = load(args.network)
    reference = load(args.reference) if args.reference else None
    with args.data.open() as stream:
        rows = [
            row
            for row in map(json.loads, stream)
            if not args.validation_only or row["split"] != "test"
        ]
    scale = fit_scale(rows)
    report: dict[str, object] = {
        "report_script_sha256": digest(Path(__file__)),
        "network_sha256": digest(args.network),
        "data_sha256": digest(args.data),
        "scale_cp": CENTIPAWN_SCALE,
        "classical_multiplier": scale,
    }
    if args.reference:
        report["reference_sha256"] = digest(args.reference)
    for split in ["validation"] if args.validation_only else ["validation", "test"]:
        report[split] = evaluate(
            [r for r in rows if r["split"] == split], network, scale, reference
        )
    print(json.dumps(report, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
