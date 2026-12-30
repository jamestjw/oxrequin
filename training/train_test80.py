import argparse
import json
from collections.abc import Iterable, Iterator
from dataclasses import asdict, dataclass
from itertools import islice
from pathlib import Path

import numpy as np
import torch
from binpack import Samples, zobrist_key
from model import Model, dense, loss
from network import WIDTHS, features
from numpy.typing import NDArray
from records import Record, digest, read_samples
from stream import stream

HELD_OUT = ("validation", "test", "bots", "engine")
SUPERBATCHES = {128: 24, 256: 96, 512: 96}


class Options(Record):
    samples: Path
    binpack: Path
    directory: Path
    width: int
    superbatches: int | None


@dataclass(frozen=True, kw_only=True)
class Settings:
    width: int
    superbatches: int
    batches: int = 6104
    batch_size: int = 8192
    initial_rate: float = 0.0015
    final_rate: float = 0.00006
    weight_decay: float = 0.01
    weight_limit: float = 1.98
    score_scale: float = 400
    seed: int = 126
    pool_chunks: int = 20
    threads: int = 4


@dataclass(frozen=True, kw_only=True)
class Superbatch:
    superbatch: int
    rate: float
    loss: float


@dataclass(frozen=True, kw_only=True)
class Log:
    settings: Settings
    binpack: str
    protected: int
    history: list[Superbatch]
    checkpoint_sha256: str
    device: str
    torch: str


def protected_keys(directory: Path) -> NDArray[np.uint64]:
    keys = [
        zobrist_key(features(sample.fen))
        for split in HELD_OUT
        for sample in read_samples(directory / f"{split}.tsv")
    ]
    return np.unique(np.array(keys, dtype=np.uint64))


def batches(
    pools: Iterable[Samples], size: int, device: str
) -> Iterator[tuple[torch.Tensor, torch.Tensor]]:
    for pool in pools:
        count = len(pool.scores) // size
        if not count:
            raise ValueError("pool smaller than a batch")
        pieces = torch.from_numpy(pool.pieces).to(device)
        scores = torch.from_numpy(pool.scores).to(device)
        order = torch.randperm(len(scores), device=device)
        for batch in torch.split(order[: count * size], size):
            yield pieces[batch], scores[batch]


def train(
    settings: Settings, pools: Iterable[Samples], checkpoint: Path, device: str
) -> list[Superbatch]:
    torch.manual_seed(settings.seed)
    model = Model(settings.width, squared=True, phased=True).to(device)
    if device == "cuda":
        model.compile()
    parameters = list(model.parameters())
    optimizer = torch.optim.AdamW(
        parameters,
        lr=settings.initial_rate,
        weight_decay=settings.weight_decay,
        fused=True,
    )
    schedule = torch.optim.lr_scheduler.CosineAnnealingLR(
        optimizer, max(1, settings.superbatches - 1), settings.final_rate
    )
    source = batches(pools, settings.batch_size, device)
    history: list[Superbatch] = []
    for superbatch in range(1, settings.superbatches + 1):
        total = torch.zeros((), device=device, dtype=torch.float64)
        for pieces, scores in islice(source, settings.batches):
            target = torch.sigmoid(scores / settings.score_scale)
            optimizer.zero_grad()
            error = loss(model, dense(pieces), target)
            error.backward()
            optimizer.step()
            with torch.no_grad():
                for parameter in parameters:
                    parameter.clamp_(-settings.weight_limit, settings.weight_limit)
            total += error.detach()
        history.append(
            Superbatch(
                superbatch=superbatch,
                rate=float(schedule.get_last_lr()[0]),
                loss=total.item() / settings.batches,
            )
        )
        print(json.dumps(asdict(history[-1])), flush=True)
        schedule.step()
        torch.save(model.state_dict(), checkpoint)
    return history


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("samples", type=Path, help="directory of prepared TSV files")
    parser.add_argument("binpack", type=Path)
    parser.add_argument("directory", type=Path, help="new directory for the results")
    parser.add_argument("--width", type=int, choices=WIDTHS, required=True)
    parser.add_argument("--superbatches", type=int, help="shorten or extend the run")
    options = Options.model_validate(vars(parser.parse_args()))
    settings = Settings(
        width=options.width,
        superbatches=options.superbatches or SUPERBATCHES[options.width],
    )
    if settings.superbatches < 1:
        parser.error("superbatches must be positive")
    torch.set_float32_matmul_precision("high")
    protected = protected_keys(options.samples)
    print(f"Protected {len(protected)} positions")
    options.directory.mkdir(parents=True)
    checkpoint = options.directory / "model.pt"
    pools = stream(
        options.binpack,
        protected,
        seed=settings.seed,
        pool_chunks=settings.pool_chunks,
        threads=settings.threads,
    )
    history = train(settings, pools, checkpoint, "cuda")
    log = Log(
        settings=settings,
        binpack=options.binpack.name,
        protected=len(protected),
        history=history,
        checkpoint_sha256=digest(checkpoint),
        device=torch.cuda.get_device_name(),
        torch=torch.__version__,
    )
    (options.directory / "training.json").write_text(
        json.dumps(asdict(log), indent=2) + "\n"
    )


if __name__ == "__main__":
    main()
