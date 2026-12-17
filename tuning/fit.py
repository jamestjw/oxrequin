import argparse
import json
from pathlib import Path

import numpy as np
from scipy.optimize import minimize, minimize_scalar
from scipy.sparse import csr_matrix, hstack
from scipy.special import expit


def load(path):
    with open(path) as src:
        count = sum(1 for _ in src) - 1
        src.seek(0)
        weights = np.fromstring(next(src), sep=" ").reshape(-1, 2)
        games = np.empty(count, dtype=np.uint64)
        rows = np.empty((count, 5))
        features = np.zeros((count, len(weights)), dtype=np.int8)
        for i, line in enumerate(src):
            game, data = line.split(" ", 1)
            games[i] = int(game, 16)
            values = np.fromstring(data, sep=" ")
            rows[i] = values[:5]
            indices = values[5:].astype(int)
            np.add.at(features[i], abs(indices) - 1, np.sign(indices))
    result, phase, mg, eg, value = rows.T
    blend = np.column_stack((phase, 128 - phase)) / 128
    features = csr_matrix(features)
    fixed = np.column_stack((mg, eg)) - features @ weights
    offset = (fixed * blend).sum(axis=1)
    design = hstack([features.multiply(b[:, None]) for b in blend.T], format="csr")
    order = np.arange(design.shape[1]).reshape(2, -1).T.ravel()
    design = design[:, order]
    design.eliminate_zeros()
    np.testing.assert_array_equal(quantize(offset + design @ weights.ravel()), value)
    return games, result, offset, design, weights


def quantize(score):
    return (np.trunc(score).astype(int) + 4) // 8 * 8


def fit(x, baseline, result, slope, penalty):
    def objective(delta):
        prediction = expit(slope * (baseline + x @ delta))
        error = prediction - result
        grad = 2 * slope * (x.T @ (error * prediction * (1 - prediction)))
        return error @ error + penalty * (delta @ delta), grad + 2 * penalty * delta

    solution = minimize(objective, np.zeros(x.shape[1]), jac=True, method="L-BFGS-B")
    if not solution.success:
        raise RuntimeError(solution.message)
    return solution.x


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("features")
    parser.add_argument(
        "--weights", type=Path, help="Save the selected weights as JSON"
    )
    args = parser.parse_args()
    games, result, offset, x, current = load(args.features)
    split = games % 10
    train, validation, test = split < 8, split == 8, split == 9
    for name, mask in zip(("train", "validation", "test"), (train, validation, test)):
        print(name, len(np.unique(games[mask])), "games,", mask.sum(), "positions")
    prior = current.copy()
    prior[48:] = 0
    baseline = offset + x @ prior.ravel()
    base_train = quantize(baseline[train])
    y = result[train]
    scale = minimize_scalar(
        lambda k: np.mean((expit(k * base_train) - y) ** 2),
        bounds=(0.0001, 0.02),
        method="bounded",
    )
    slope = scale.x
    print("logistic slope", slope)

    def loss(weights, mask):
        scores = quantize(offset[mask] + x[mask] @ weights.ravel())
        return (expit(slope * scores) - result[mask]) ** 2

    def select(include_structure):
        # On rank seven every pawn is passed, so only fit the square values there.
        active = np.arange(len(prior)) != 53
        if not include_structure:
            active[54:] = False
        design = x[train][:, active.repeat(2)]
        choices = []
        for penalty in (0.0001, 0.001, 0.01):
            delta = fit(design, baseline[train], y, slope, penalty)
            weights = prior.copy()
            weights[active] += delta.reshape(-1, 2)
            weights[:48] = 2 * np.rint(weights[:48] / 2)
            weights = np.rint(weights).astype(int)
            mse = loss(weights, validation).mean()
            print("penalty", penalty, "validation MSE", mse)
            choices.append((mse, weights))
        return min(choices, key=lambda pair: pair[0])[1]

    print("square values and passers only")
    restricted = select(False)
    print("including pawn structure")
    best = select(True)
    base_loss = loss(prior, test)
    tuned_loss = loss(best, test)
    print("no passer bonus test MSE", base_loss.mean())
    print("current test MSE", loss(current, test).mean())
    restricted_loss = loss(restricted, test)
    print("tuned without structure test MSE", restricted_loss.mean())
    print("tuned test MSE", tuned_loss.mean())
    _, ids = np.unique(games[test], return_inverse=True)
    for name, ref in [("no pawn terms", base_loss), ("restricted", restricted_loss)]:
        delta = tuned_loss - ref
        by_game = np.bincount(ids, weights=delta - delta.mean())
        print(
            "MSE delta vs",
            name,
            delta.mean(),
            "cluster SE",
            np.linalg.norm(by_game) / len(delta),
        )
    for phase in range(2):
        print("PSQT source values, rank 7 down to 2")
        print((best[:48, phase] // 2).reshape(6, 8)[::-1])
    print("passed bonuses, rank 2 through 7")
    print(best[48:54])
    print("isolated, backward, connected")
    print(best[54:])
    if args.weights:
        args.weights.write_text(json.dumps(best.tolist()) + "\n")


if __name__ == "__main__":
    main()
