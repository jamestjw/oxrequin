import argparse
import json
from collections.abc import Sequence
from pathlib import Path
from typing import Protocol

import chess
import numpy as np
from network import CENTIPAWN_SCALE, load
from numpy.typing import ArrayLike, NDArray
from records import Record, Row, digest, read_rows

type Interval = tuple[float, float]


class Predictor(Protocol):
    def predict(self, fens: Sequence[str]) -> NDArray[np.int64]: ...


class Options(Record):
    data: Path
    network: Path
    reference: Path | None
    validation_only: bool


class Group(Record):
    positions: int
    classical: float
    calibrated: float
    integer: float
    difference_95: Interval
    reference: float | None


class Evaluation(Record):
    games: int
    groups: dict[str, Group]
    difference: float
    difference_vs_calibrated_95: Interval
    passed: bool
    difference_vs_reference_95: Interval | None


class Report(Record):
    report_script_sha256: str
    network_sha256: str
    data_sha256: str
    scale_cp: int
    classical_multiplier: float
    reference_sha256: str | None
    validation: Evaluation
    test: Evaluation | None


def probability(cp: ArrayLike) -> NDArray[np.float64]:
    return 1 / (1 + np.exp(-np.asarray(cp, dtype=np.float64) / CENTIPAWN_SCALE))


def fit_scale(rows: Sequence[Row]) -> float:
    training = [row for row in rows if row.split == "train"]
    if not training:
        raise ValueError("empty training split")
    classical = np.array([row.classical_cp for row in training])
    teacher = probability([row.cp for row in training])

    def error(scale: float) -> float:
        return float(np.mean((probability(scale * classical) - teacher) ** 2))

    return min((step / 40 for step in range(4, 161)), key=error)


def interval(games: Sequence[str], differences: NDArray[np.float64]) -> Interval:
    _, ids = np.unique(games, return_inverse=True)
    sizes = np.bincount(ids)
    sums = np.bincount(ids, weights=differences)
    rng = np.random.default_rng(126)
    samples: list[NDArray[np.float64]] = []
    for _ in range(50):
        indices = rng.integers(len(sizes), size=(100, len(sizes)))
        samples.append(sums[indices].sum(axis=1) / sizes[indices].sum(axis=1))
    means = np.concatenate(samples)
    return float(np.quantile(means, 0.025)), float(np.quantile(means, 0.975))


def position_groups(
    fens: Sequence[str], teacher: NDArray[np.int64]
) -> dict[str, NDArray[np.bool]]:
    white = np.array([fen.split()[1] == "w" for fen in fens])
    pieces = np.array([chess.popcount(chess.Board(fen).occupied) for fen in fens])
    return {
        "all": np.ones(len(fens), dtype=np.bool),
        "white": white,
        "black": ~white,
        "teacher within 100 cp": np.abs(teacher) <= 100,
        "6-12 pieces": pieces <= 12,
        "13-24 pieces": (pieces > 12) & (pieces <= 24),
        "25-32 pieces": pieces > 24,
    }


def evaluate(
    rows: Sequence[Row],
    network: Predictor,
    scale: float,
    reference: Predictor | None = None,
) -> Evaluation:
    if not rows:
        raise ValueError("empty evaluation split")
    fens = [row.fen for row in rows]
    games = np.array([row.game for row in rows])
    teacher = np.array([row.cp for row in rows], dtype=np.int64)
    classical = np.array([row.classical_cp for row in rows], dtype=np.float64)
    target = probability(teacher)

    def errors(cp: NDArray[np.int64] | NDArray[np.float64]) -> NDArray[np.float64]:
        if cp.shape != target.shape or not np.isfinite(cp).all():
            raise ValueError("invalid predictions")
        return (probability(cp) - target) ** 2

    baseline = errors(classical)
    calibrated = errors(scale * classical)
    integer = errors(network.predict(fens))
    previous = errors(reference.predict(fens)) if reference else None

    def mean(values: NDArray[np.float64], mask: NDArray[np.bool]) -> float:
        return float(values[mask].mean())

    def difference(
        other: NDArray[np.float64], mask: NDArray[np.bool] | slice = slice(None)
    ) -> Interval:
        return interval(games[mask].tolist(), (integer - other)[mask])

    groups = {
        name: Group(
            positions=int(mask.sum()),
            classical=mean(baseline, mask),
            calibrated=mean(calibrated, mask),
            integer=mean(integer, mask),
            difference_95=difference(baseline, mask),
            reference=None if previous is None else mean(previous, mask),
        )
        for name, mask in position_groups(fens, teacher).items()
        if mask.any()
    }
    against_calibrated = difference(calibrated)
    against_reference = None if previous is None else difference(previous)
    required = [groups["all"].difference_95]
    if against_reference:
        required += [against_calibrated, against_reference]
    return Evaluation(
        games=len(set(games.tolist())),
        groups=groups,
        difference=float((integer - baseline).mean()),
        difference_vs_calibrated_95=against_calibrated,
        passed=all(high < 0 for _, high in required),
        difference_vs_reference_95=against_reference,
    )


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
    options = Options.model_validate(vars(parser.parse_args()))
    network = load(options.network)
    reference = load(options.reference) if options.reference else None
    rows = [
        row
        for row in read_rows(options.data)
        if not options.validation_only or row.split != "test"
    ]
    scale = fit_scale(rows)
    validation = [row for row in rows if row.split == "validation"]
    test = [row for row in rows if row.split == "test"]
    report = Report(
        report_script_sha256=digest(Path(__file__)),
        network_sha256=digest(options.network),
        data_sha256=digest(options.data),
        scale_cp=CENTIPAWN_SCALE,
        classical_multiplier=scale,
        reference_sha256=digest(options.reference) if options.reference else None,
        validation=evaluate(validation, network, scale, reference),
        test=None
        if options.validation_only
        else evaluate(test, network, scale, reference),
    )
    content = report.model_dump(exclude_none=True)
    print(json.dumps(content, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
