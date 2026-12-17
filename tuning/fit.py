import argparse

import numpy as np
from scipy.optimize import minimize, minimize_scalar
from scipy.special import expit


def load(path):
    with open(path) as src:
        count = sum(1 for _ in src) - 1
        src.seek(0)
        weights = np.fromstring(next(src), sep=" ").reshape(54, 2)
        games = np.empty(count, dtype=np.uint64)
        rows = np.empty((count, 5))
        features = np.zeros((count, 54), dtype=np.int8)
        for i, line in enumerate(src):
            game, data = line.split(" ", 1)
            games[i] = int(game, 16)
            values = np.fromstring(data, sep=" ")
            rows[i] = values[:5]
            indices = values[5:].astype(int)
            np.add.at(features[i], abs(indices) - 1, np.sign(indices))
    result, phase, mg, eg, value = rows.T
    blend = np.column_stack((phase, 128 - phase)) / 128
    fixed = np.column_stack((mg, eg)) - features @ weights
    offset = (fixed * blend).sum(axis=1)
    design = (features[:, :, None] * blend[:, None, :]).reshape(count, -1)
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

    # On rank seven every pawn is passed, so only fit the square values there.
    design = x[train, :-2]
    choices = []
    for penalty in (0.0001, 0.001, 0.01):
        delta = fit(design, baseline[train], y, slope, penalty)
        weights = prior.copy()
        weights[:-1] += delta.reshape(-1, 2)
        weights[:48] = 2 * np.rint(weights[:48] / 2)
        weights = np.rint(weights).astype(int)
        mse = loss(weights, validation).mean()
        print("penalty", penalty, "validation MSE", mse)
        choices.append((mse, weights))
    _, best = min(choices, key=lambda pair: pair[0])
    base_loss = loss(prior, test)
    tuned_loss = loss(best, test)
    print("no passer bonus test MSE", base_loss.mean())
    print("current test MSE", loss(current, test).mean())
    print("tuned test MSE", tuned_loss.mean())
    delta = tuned_loss - base_loss
    _, ids = np.unique(games[test], return_inverse=True)
    by_game = np.bincount(ids, weights=delta - delta.mean())
    print(
        "MSE delta vs no passer bonus",
        delta.mean(),
        "cluster SE",
        np.linalg.norm(by_game) / len(delta),
    )
    for phase in range(2):
        print("PSQT source values, rank 7 down to 2")
        print((best[:48, phase] // 2).reshape(6, 8)[::-1])
    print("passed bonuses, rank 2 through 7")
    print(best[48:])


if __name__ == "__main__":
    main()
