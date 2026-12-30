import argparse
import json
import platform
import sys
from collections.abc import Container, Sequence
from pathlib import Path
from typing import TypedDict

import numpy as np
import torch
from label import Row, digest, exclusions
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
from torch import Tensor


class Target(TypedDict):
    fen: str
    cp: int


def encode(rows: Sequence[Target]) -> tuple[Tensor, Tensor]:
    active = np.zeros((len(rows), 2, INPUTS), dtype=np.uint8)
    for i, row in enumerate(rows):
        us = np.array(features(row["fen"]), dtype=np.int32)
        active[i, 0, us] = 1
        active[i, 1, reverse(us)] = 1
    target = torch.tensor([row["cp"] for row in rows], dtype=torch.float32)
    return torch.from_numpy(active), torch.sigmoid(target / CENTIPAWN_SCALE)


def placement(fen: str) -> str:
    board, turn, *_ = fen.split()
    if turn == "b":
        return "/".join(reversed(board.swapcase().split("/")))
    return board


def mirror_mask(rows: Sequence[Target], protected: Container[str]) -> Tensor:
    def eligible(fen: str) -> bool:
        if fen.split()[2] != "-":
            return False
        reflected = "/".join(rank[::-1] for rank in placement(fen).split("/"))
        return reflected not in protected

    return torch.tensor([eligible(row["fen"]) for row in rows], dtype=torch.bool)


def reflect_files(x: Tensor, mask: Tensor) -> Tensor:
    flipped = x.reshape(len(x), 2, -1, 8).flip(-1).reshape_as(x)
    return torch.where(mask[:, None, None], flipped, x)


def train(
    rows: Sequence[Row],
    directory: Path,
    epochs: int,
    *,
    width: int,
    squared: bool,
    device: str,
    phased: bool = False,
    protected: set[str] | None = None,
) -> dict[str, object]:
    training = [row for row in rows if row["split"] == "train"]
    x, y = encode(training)
    validation = [row for row in rows if row["split"] == "validation"]
    vx, vy = encode(validation)
    if not len(x) or not len(vx):
        raise ValueError("need training and validation games")
    model = Model(width, squared=squared, phased=phased).to(device)
    x, y, vx, vy = (tensor.to(device) for tensor in (x, y, vx, vy))
    eligible = None
    if protected is not None:
        eligible = mirror_mask(training, protected).to(device)
    generator = torch.Generator(device=device).manual_seed(torch.initial_seed() ^ 1)
    optimizer = torch.optim.AdamW(model.parameters(), lr=0.001)
    schedule = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, epochs)
    path = directory / "model.nnue"
    best = float("inf")
    history: list[dict[str, float]] = []
    for epoch in range(1, epochs + 1):
        total = torch.zeros((), device=device, dtype=torch.float64)
        mask = None
        if eligible is not None:
            mask = eligible & (
                torch.rand(len(x), device=device, generator=generator) < 0.5
            )
        for batch in torch.split(torch.randperm(len(x), device=device), 1024):
            optimizer.zero_grad()
            inputs = x[batch]
            if mask is not None:
                inputs = reflect_files(inputs, mask[batch])
            error = loss(model, inputs, y[batch])
            error.backward()
            optimizer.step()
            total += error.detach().double() * len(batch)
        schedule.step()
        with torch.no_grad():
            val = loss(model, vx, vy).item()
        if val < best:
            model.save(path)
            best = val
        history.append(
            {"epoch": epoch, "train": total.item() / len(x), "validation": val}
        )
        print(json.dumps(history[-1]), flush=True)
    fens = [row["fen"] for row in validation]
    network = load(path)
    scores = network.predict(fens)
    integer_loss = (
        ((torch.tensor(scores / CENTIPAWN_SCALE).sigmoid() - vy.cpu()) ** 2)
        .mean()
        .item()
    )
    examples = [{"fen": fen, "cp": int(cp)} for fen, cp in zip(fens[:8], scores[:8])]
    (directory / "examples.json").write_text(json.dumps(examples, indent=2) + "\n")
    return {
        "history": history,
        "best_validation": best,
        "integer_validation": integer_loss,
        "mirror_eligible": int(eligible.sum()) if eligible is not None else 0,
        "accumulator_scale": network.accumulator_scale,
        "accumulator_bound": accumulator_bound(network.weights, network.hidden_bias),
    }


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
    args = parser.parse_args()
    if args.epochs < 1:
        parser.error("epochs must be positive")
    if args.phase_buckets and not args.screlu:
        parser.error("--phase-buckets requires --screlu")
    if args.protect and not args.mirror_files:
        parser.error("--protect requires --mirror-files")
    torch.set_num_threads(4)
    torch.manual_seed(args.seed)
    protected = None
    if args.mirror_files:
        protected, _ = exclusions(None)
        for path in args.protect:
            with path.open() as stream:
                protected.update(
                    placement(row["fen"]) for row in map(json.loads, stream)
                )
    rows: list[Row] = []
    with args.data.open() as stream:
        for row in map(json.loads, stream):
            if protected is not None and row["split"] != "train":
                protected.add(placement(row["fen"]))
            if row["split"] != "test":
                rows.append(row)
    args.directory.mkdir(parents=True)
    result = train(
        rows,
        args.directory,
        args.epochs,
        width=args.width,
        squared=args.screlu,
        device=args.device,
        phased=args.phase_buckets,
        protected=protected,
    )
    result.update(
        seed=args.seed,
        width=args.width,
        activation="screlu" if args.screlu else "crelu",
        buckets=BUCKETS if args.phase_buckets else 1,
        device=torch.cuda.get_device_name() if args.device == "cuda" else "cpu",
        epochs=args.epochs,
        command=sys.argv,
        python=platform.python_version(),
        torch=torch.__version__,
        numpy=np.__version__,
        data_sha256=digest(args.data),
        protected_sha256={str(path): digest(path) for path in args.protect},
        network_sha256=digest(args.directory / "model.nnue"),
        sources={p.name: digest(p) for p in sorted(Path(__file__).parent.glob("*.py"))},
    )
    (args.directory / "training.json").write_text(json.dumps(result, indent=2) + "\n")
    print("integer validation loss", result["integer_validation"])


if __name__ == "__main__":
    main()
