import argparse
from pathlib import Path

import numpy as np
from network import (
    BUCKETS,
    CENTIPAWN_SCALE,
    HEADER,
    INPUTS,
    INTERPOLATED,
    OUTPUT_SCALE,
    PIECE_COUNTS,
    load,
    phase,
    quantize,
)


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
            HEADER.pack(
                INTERPOLATED,
                INPUTS,
                len(network.hidden_bias),
                network.accumulator_scale,
                OUTPUT_SCALE,
                CENTIPAWN_SCALE,
            )
        )
        dst.write(network.weights.tobytes())
        dst.write(network.hidden_bias.tobytes())
        dst.write(quantize(output_weights, 1, "<i2").tobytes())
        dst.write(quantize(output_bias, 1, "<i4").tobytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    interpolate(args.source, args.destination)
