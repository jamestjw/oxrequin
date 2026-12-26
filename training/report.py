import argparse
import json
from pathlib import Path

import chess
import numpy as np
from label import digest
from network import SCALE, load


def probability(cp):
    return 1 / (1 + np.exp(-np.asarray(cp, dtype=np.float64) / SCALE))


def fit_scale(rows):
    training = [r for r in rows if r["split"] == "train"]
    if not training:
        raise ValueError("empty training split")
    classical = np.array([row["classical_cp"] for row in training])
    teacher = probability([row["cp"] for row in training])
    return min(
        (step / 40 for step in range(4, 161)),
        key=lambda scale: np.mean((probability(scale * classical) - teacher) ** 2),
    )


def interval(games, differences):
    _, ids = np.unique(games, return_inverse=True)
    sizes = np.bincount(ids)
    sums = np.bincount(ids, weights=differences)
    rng = np.random.default_rng(126)
    samples = []
    for _ in range(50):
        indices = rng.integers(len(sizes), size=(100, len(sizes)))
        samples.extend(sums[indices].sum(axis=1) / sizes[indices].sum(axis=1))
    return np.quantile(samples, [0.025, 0.975]).tolist()


def evaluate(rows, model, scale):
    if not rows:
        raise ValueError("empty evaluation split")
    fens = [row["fen"] for row in rows]
    games = [row["game"] for row in rows]
    teacher = np.array([row["cp"] for row in rows])
    target = probability(teacher)
    classical = np.array([row["classical_cp"] for row in rows])
    prediction = probability(model.predict(fens))
    if prediction.shape != target.shape or not np.isfinite(prediction).all():
        raise ValueError("invalid network predictions")
    baseline = (probability(classical) - target) ** 2
    calibrated = (probability(scale * classical) - target) ** 2
    integer = (prediction - target) ** 2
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
    results = {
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
    return {
        "games": len(set(games)),
        "groups": results,
        "difference": float(delta.mean()),
        "difference_vs_calibrated_95": interval(games, integer - calibrated),
        "passed": results["all"]["difference_95"][1] < 0,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("data", type=Path)
    parser.add_argument("network", type=Path)
    args = parser.parse_args()
    model = load(args.network)
    with args.data.open() as stream:
        rows = list(map(json.loads, stream))
    scale = fit_scale(rows)
    report = {
        "report_script_sha256": digest(Path(__file__)),
        "network_sha256": digest(args.network),
        "data_sha256": digest(args.data),
        "scale_cp": SCALE,
        "classical_multiplier": scale,
        "validation": evaluate(
            [r for r in rows if r["split"] == "validation"], model, scale
        ),
        "test": evaluate([r for r in rows if r["split"] == "test"], model, scale),
    }
    print(json.dumps(report, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
