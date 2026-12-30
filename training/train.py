import argparse
import json
import platform
import sys
from collections.abc import Container, Sequence
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Literal

import numpy as np
import torch
from model import Model, loss
from network import (
    BUCKETS,
    CENTIPAWN_SCALE,
    INPUTS,
    WIDTH,
    WIDTHS,
    accumulator_bound,
    features,
    load,
    reverse,
)
from records import Record, Row, digest, placement, read_rows, reserved_placements
from torch import Tensor


class Options(Record):
    data: Path
    directory: Path
    seed: int
    epochs: int
    device: Literal["cpu", "cuda"]
    screlu: bool
    phase_buckets: bool
    mirror_files: bool
    protect: list[Path]
    width: int


@dataclass(frozen=True, kw_only=True)
class Settings:
    epochs: int
    width: int
    squared: bool
    phased: bool
    device: str


@dataclass(frozen=True, kw_only=True)
class Epoch:
    epoch: int
    train: float
    validation: float


@dataclass(frozen=True, kw_only=True)
class Outcome:
    history: list[Epoch]
    best_validation: float
    integer_validation: float
    mirror_eligible: int
    accumulator_scale: int
    accumulator_bound: int


@dataclass(frozen=True, kw_only=True)
class Provenance:
    seed: int
    width: int
    activation: str
    buckets: int
    device: str
    epochs: int
    command: list[str]
    python: str
    torch: str
    numpy: str
    data_sha256: str
    protected_sha256: dict[str, str]
    network_sha256: str
    sources: dict[str, str]


def encode(fens: Sequence[str]) -> Tensor:
    active = np.zeros((len(fens), 2, INPUTS), dtype=np.uint8)
    for i, fen in enumerate(fens):
        us = np.array(features(fen), dtype=np.int32)
        active[i, 0, us] = 1
        active[i, 1, reverse(us)] = 1
    return torch.from_numpy(active)


def expected_scores(centipawns: Sequence[int]) -> Tensor:
    cp = torch.tensor(centipawns, dtype=torch.float32)
    return torch.sigmoid(cp / CENTIPAWN_SCALE)


def mirror_mask(fens: Sequence[str], protected: Container[str]) -> Tensor:
    def eligible(fen: str) -> bool:
        if fen.split()[2] != "-":
            return False
        reflected = "/".join(rank[::-1] for rank in placement(fen).split("/"))
        return reflected not in protected

    return torch.tensor([eligible(fen) for fen in fens], dtype=torch.bool)


def reflect_files(x: Tensor, mask: Tensor) -> Tensor:
    flipped = x.reshape(len(x), 2, -1, 8).flip(-1).reshape_as(x)
    return torch.where(mask[:, None, None], flipped, x)


def run_epoch(
    model: Model,
    optimizer: torch.optim.Optimizer,
    x: Tensor,
    y: Tensor,
    mirrored: Tensor | None,
) -> float:
    total = torch.zeros((), device=x.device, dtype=torch.float64)
    for batch in torch.split(torch.randperm(len(x), device=x.device), 1024):
        optimizer.zero_grad()
        inputs = x[batch]
        if mirrored is not None:
            inputs = reflect_files(inputs, mirrored[batch])
        error = loss(model, inputs, y[batch])
        error.backward()
        optimizer.step()
        total += error.detach().double() * len(batch)
    return total.item() / len(x)


def train(
    rows: Sequence[Row],
    directory: Path,
    settings: Settings,
    *,
    protected: Container[str] | None = None,
) -> Outcome:
    training = [row for row in rows if row.split == "train"]
    validation = [row for row in rows if row.split == "validation"]
    if not training or not validation:
        raise ValueError("need training and validation games")
    device = settings.device
    x = encode([row.fen for row in training]).to(device)
    y = expected_scores([row.cp for row in training]).to(device)
    vx = encode([row.fen for row in validation]).to(device)
    vy = expected_scores([row.cp for row in validation]).to(device)
    model = Model(settings.width, squared=settings.squared, phased=settings.phased).to(
        device
    )
    eligible = None
    if protected is not None:
        eligible = mirror_mask([row.fen for row in training], protected).to(device)
    generator = torch.Generator(device=device).manual_seed(torch.initial_seed() ^ 1)
    optimizer = torch.optim.AdamW(model.parameters(), lr=0.001)
    schedule = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, settings.epochs)
    path = directory / "model.nnue"
    best = float("inf")
    history: list[Epoch] = []
    for epoch in range(1, settings.epochs + 1):
        mirrored = None
        if eligible is not None:
            chosen = torch.rand(len(x), device=device, generator=generator) < 0.5
            mirrored = eligible & chosen
        training_loss = run_epoch(model, optimizer, x, y, mirrored)
        schedule.step()
        with torch.no_grad():
            validation_loss = loss(model, vx, vy).item()
        if validation_loss < best:
            model.save(path)
            best = validation_loss
        history.append(
            Epoch(epoch=epoch, train=training_loss, validation=validation_loss)
        )
        print(json.dumps(asdict(history[-1])), flush=True)
    network = load(path)
    fens = [row.fen for row in validation]
    scores = network.predict(fens)
    integer = torch.tensor(scores / CENTIPAWN_SCALE).sigmoid()
    examples = [{"fen": fen, "cp": int(cp)} for fen, cp in zip(fens[:8], scores[:8])]
    (directory / "examples.json").write_text(json.dumps(examples, indent=2) + "\n")
    return Outcome(
        history=history,
        best_validation=best,
        integer_validation=((integer - vy.cpu()) ** 2).mean().item(),
        mirror_eligible=0 if eligible is None else int(eligible.sum()),
        accumulator_scale=network.accumulator_scale,
        accumulator_bound=accumulator_bound(network.weights, network.hidden_bias),
    )


def protected_placements(options: Options) -> set[str]:
    protected = reserved_placements()
    for path in options.protect:
        protected.update(placement(row.fen) for row in read_rows(path))
    protected.update(
        placement(row.fen) for row in read_rows(options.data) if row.split != "train"
    )
    return protected


def provenance(options: Options) -> Provenance:
    cuda = options.device == "cuda"
    return Provenance(
        seed=options.seed,
        width=options.width,
        activation="screlu" if options.screlu else "crelu",
        buckets=BUCKETS if options.phase_buckets else 1,
        device=torch.cuda.get_device_name() if cuda else "cpu",
        epochs=options.epochs,
        command=sys.argv,
        python=platform.python_version(),
        torch=torch.__version__,
        numpy=np.__version__,
        data_sha256=digest(options.data),
        protected_sha256={str(path): digest(path) for path in options.protect},
        network_sha256=digest(options.directory / "model.nnue"),
        sources={p.name: digest(p) for p in sorted(Path(__file__).parent.glob("*.py"))},
    )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("data", type=Path)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--seed", type=int, default=126)
    parser.add_argument("--epochs", type=int, default=30)
    parser.add_argument("--device", choices=["cpu", "cuda"], default="cpu")
    parser.add_argument("--screlu", action="store_true")
    parser.add_argument("--phase-buckets", action="store_true")
    parser.add_argument(
        "--mirror-files",
        action="store_true",
        help="randomly reflect training positions without castling rights",
    )
    parser.add_argument(
        "--protect",
        action="append",
        type=Path,
        default=[],
        help="additional JSONL inputs to exclude from reflection",
    )
    parser.add_argument("--width", type=int, choices=WIDTHS, default=WIDTH)
    options = Options.model_validate(vars(parser.parse_args()))
    if options.epochs < 1:
        parser.error("epochs must be positive")
    if options.phase_buckets and not options.screlu:
        parser.error("--phase-buckets requires --screlu")
    if options.protect and not options.mirror_files:
        parser.error("--protect requires --mirror-files")
    torch.set_num_threads(4)
    torch.manual_seed(options.seed)
    protected = protected_placements(options) if options.mirror_files else None
    rows = [row for row in read_rows(options.data) if row.split != "test"]
    options.directory.mkdir(parents=True)
    settings = Settings(
        epochs=options.epochs,
        width=options.width,
        squared=options.screlu,
        phased=options.phase_buckets,
        device=options.device,
    )
    outcome = train(rows, options.directory, settings, protected=protected)
    log = asdict(outcome) | asdict(provenance(options))
    (options.directory / "training.json").write_text(json.dumps(log, indent=2) + "\n")
    print("integer validation loss", outcome.integer_validation)


if __name__ == "__main__":
    main()
