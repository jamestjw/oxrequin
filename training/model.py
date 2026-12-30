from collections.abc import Callable
from pathlib import Path

import numpy as np
import torch
from network import (
    BUCKETS,
    CENTIPAWN_SCALE,
    INPUTS,
    WIDTH,
    export,
    phase,
    reverse,
)
from numpy.typing import NDArray
from torch import Tensor, nn


def dense(pieces: Tensor) -> Tensor:
    us = torch.zeros(
        len(pieces), INPUTS + 1, dtype=torch.uint8, device=pieces.device
    ).scatter_(1, pieces.long(), 1)
    them = reverse(torch.arange(INPUTS, device=pieces.device))
    return torch.stack([us[:, :INPUTS], us[:, them]], dim=1)


def array(parameter: Tensor) -> NDArray[np.float32]:
    return np.asarray(parameter.detach().cpu().numpy(), dtype=np.float32)


class Model(nn.Module):
    __call__: Callable[[Tensor], Tensor]

    def __init__(
        self, width: int = WIDTH, *, squared: bool = False, phased: bool = False
    ) -> None:
        super().__init__()
        if phased and not squared:
            raise ValueError("phase buckets require SCReLU")
        self.squared = squared
        self.phased = phased
        self.hidden = nn.Linear(INPUTS, width)
        self.output = nn.Linear(2 * width, 1)
        material = torch.tensor([100, 320, 330, 500, 900, 0]).repeat_interleave(64)
        units = width // 2
        span = 5000
        signed = torch.cat([material, -material]) / span
        contribution = span / (2 * units * CENTIPAWN_SCALE)
        with torch.no_grad():
            self.hidden.weight[:units] = signed + torch.randn(units, INPUTS) * 0.001
            self.hidden.bias.fill_(0.5)
            self.output.weight[0, :units] = contribution
            self.output.weight[0, width : width + units] = -contribution
            self.output.bias.zero_()
            if phased:
                shared = self.output
                self.output = nn.Linear(2 * width, BUCKETS)
                self.output.weight.copy_(shared.weight)
                self.output.bias.copy_(shared.bias)

    def forward(self, x: Tensor) -> Tensor:
        hidden: Tensor = self.hidden(x.float())
        sums = hidden.clamp(0, 1)
        if self.squared:
            sums = sums.square()
        scores: Tensor = self.output(sums.flatten(1))
        if self.phased:
            bucket = phase(x[:, 0].sum(dim=1, dtype=torch.long)).clamp(0, BUCKETS - 1)
            scores = scores.gather(1, bucket[:, None])
        return scores.squeeze(1)

    def save(self, path: Path) -> None:
        export(
            path,
            array(self.hidden.weight).T,
            array(self.hidden.bias),
            array(self.output.weight),
            array(self.output.bias),
            squared=self.squared,
            phased=self.phased,
        )


def loss(model: Model, x: Tensor, target: Tensor) -> Tensor:
    return (model(x).sigmoid() - target).square().mean()
