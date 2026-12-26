import argparse
from pathlib import Path

import numpy as np
from network import (
    BUCKETS,
    HEADER,
    INPUTS,
    INTERPOLATED,
    OUT,
    PIECE_COUNTS,
    SCALE,
    load,
    phase,
    quantize,
)


def interpolate(source, destination):
    net = load(source)
    if len(net.offset) != BUCKETS:
        raise ValueError("expected an eight-output OXNNUE03 network")
    sizes = np.arange(6, 6 + PIECE_COUNTS)
    centers = [sizes[phase(sizes) == i].mean() for i in range(BUCKETS)]
    index = np.interp(sizes, centers, np.arange(BUCKETS))
    left = np.floor(index).astype(int)
    right = np.ceil(index).astype(int)
    fraction = (index - left)[:, None]
    output = net.output[left] * (1 - fraction) + net.output[right] * fraction
    bias = np.interp(sizes, centers, net.offset)
    with destination.open("xb") as dst:
        dst.write(
            HEADER.pack(INTERPOLATED, INPUTS, len(net.bias), net.scale, OUT, SCALE)
        )
        dst.write(net.weights.tobytes())
        dst.write(net.bias.tobytes())
        dst.write(quantize(output, 1, "<i2").tobytes())
        dst.write(quantize(bias, 1, "<i4").tobytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    interpolate(args.source, args.destination)
