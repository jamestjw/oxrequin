import argparse
import json
import platform
import sys
from pathlib import Path

import numpy as np
import torch
from label import digest
from network import INPUTS, SCALE, WIDTH, export, features, load, reverse
from torch import nn


def encode(rows):
    active = np.zeros((len(rows), 2, INPUTS), dtype=np.uint8)
    for i, row in enumerate(rows):
        us = np.array(features(row["fen"]), dtype=np.int32)
        active[i, 0, us] = 1
        active[i, 1, reverse(us)] = 1
    target = torch.tensor([row["cp"] for row in rows], dtype=torch.float32)
    return torch.from_numpy(active), torch.sigmoid(target / SCALE)


class Model(nn.Module):
    def __init__(self):
        super().__init__()
        self.hidden = nn.Linear(INPUTS, WIDTH)
        self.output = nn.Linear(2 * WIDTH, 1)
        material = torch.tensor([100, 320, 330, 500, 900, 0]).repeat_interleave(64)
        units = WIDTH // 2
        span = 5000
        signed = torch.cat([material, -material]) / span
        contribution = span / (2 * units * SCALE)
        with torch.no_grad():
            self.hidden.weight[:units] = signed + torch.randn(units, INPUTS) * 0.001
            self.hidden.bias.fill_(0.5)
            self.output.weight[0, :units] = contribution
            self.output.weight[0, WIDTH : WIDTH + units] = -contribution
            self.output.bias.zero_()

    def forward(self, x):
        sums = self.hidden(x.float()).clamp(0, 1)
        return self.output(sums.flatten(1)).squeeze(1)

    def save(self, path):
        export(
            path,
            self.hidden.weight.detach().numpy().T,
            self.hidden.bias.detach().numpy(),
            self.output.weight.detach().numpy(),
            self.output.bias.detach().numpy(),
        )


def loss(model, x, target):
    return (model(x).sigmoid() - target).square().mean()


def train(rows, directory, epochs):
    x, y = encode([row for row in rows if row["split"] == "train"])
    validation = [row for row in rows if row["split"] == "validation"]
    vx, vy = encode(validation)
    if not len(x) or not len(vx):
        raise ValueError("need training and validation games")
    model = Model()
    optimizer = torch.optim.AdamW(model.parameters(), lr=0.001)
    schedule = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, epochs)
    path = directory / "model.nnue"
    best = float("inf")
    history = []
    for epoch in range(1, epochs + 1):
        total = 0.0
        for batch in torch.randperm(len(x)).split(1024):
            optimizer.zero_grad()
            error = loss(model, x[batch], y[batch])
            error.backward()
            optimizer.step()
            total += error.item() * len(batch)
        schedule.step()
        with torch.no_grad():
            val = loss(model, vx, vy).item()
        if val < best:
            model.save(path)
            best = val
        history.append({"epoch": epoch, "train": total / len(x), "validation": val})
        print(json.dumps(history[-1]), flush=True)
    fens = [row["fen"] for row in validation]
    scores = load(path).predict(fens)
    integer_loss = ((torch.tensor(scores / SCALE).sigmoid() - vy) ** 2).mean().item()
    examples = [{"fen": fen, "cp": int(cp)} for fen, cp in zip(fens[:8], scores[:8])]
    (directory / "examples.json").write_text(json.dumps(examples, indent=2) + "\n")
    return {
        "history": history,
        "best_validation": best,
        "integer_validation": integer_loss,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("data", type=Path)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--seed", type=int, default=126)
    parser.add_argument("--epochs", type=int, default=30)
    args = parser.parse_args()
    if args.epochs < 1:
        parser.error("epochs must be positive")
    torch.set_num_threads(4)
    torch.manual_seed(args.seed)
    with args.data.open() as stream:
        rows = [row for row in map(json.loads, stream) if row["split"] != "test"]
    args.directory.mkdir(parents=True)
    result = train(rows, args.directory, args.epochs)
    result.update(
        seed=args.seed,
        epochs=args.epochs,
        command=sys.argv,
        python=platform.python_version(),
        torch=torch.__version__,
        numpy=np.__version__,
        data_sha256=digest(args.data),
        network_sha256=digest(args.directory / "model.nnue"),
        sources={p.name: digest(p) for p in sorted(Path(__file__).parent.glob("*.py"))},
    )
    (args.directory / "training.json").write_text(json.dumps(result, indent=2) + "\n")
    print("integer validation loss", result["integer_validation"])


if __name__ == "__main__":
    main()
