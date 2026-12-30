import argparse
from pathlib import Path

import numpy as np
from network import (
    BUCKETS,
    INTERPOLATED,
    PIECE_COUNTS,
    load,
    phase,
    quantize,
    serialize,
)
from records import Record


class Options(Record):
    source: Path
    destination: Path


def interpolate(source: Path, destination: Path) -> None:
    network = load(source)
    if len(network.output_bias) != BUCKETS:
        raise ValueError("expected an eight-output OXNNUE03 network")
    sizes = np.arange(6, 6 + PIECE_COUNTS)
    centers = [sizes[phase(sizes) == i].mean() for i in range(BUCKETS)]
    index = np.interp(sizes, centers, np.arange(BUCKETS))
    left = np.floor(index).astype(int)
    right = np.ceil(index).astype(int)
    fraction = (index - left)[:, None]
    output_weights = (
        network.output_weights[left] * (1 - fraction)
        + network.output_weights[right] * fraction
    )
    output_bias = np.interp(sizes, centers, network.output_bias)
    with destination.open("xb") as dst:
        dst.write(
            serialize(
                INTERPOLATED,
                network.accumulator_scale,
                network.weights,
                network.hidden_bias,
                quantize(output_weights, 1, "<i2"),
                quantize(output_bias, 1, "<i4"),
            )
        )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    options = Options.model_validate(vars(parser.parse_args()))
    interpolate(options.source, options.destination)


if __name__ == "__main__":
    main()
