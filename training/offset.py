import argparse
from pathlib import Path

from network import CENTIPAWN_SCALE, OUTPUT_SCALE, load, quantize


def offset(source, destination, centipawns):
    network = load(source)
    step = round(
        centipawns * network.accumulator_scale * OUTPUT_SCALE / CENTIPAWN_SCALE
    )
    biases = quantize(network.output_bias + step, 1, "<i4").tobytes()
    with destination.open("xb") as dst:
        dst.write(source.read_bytes()[: -len(biases)] + biases)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("centipawns", type=int)
    args = parser.parse_args()
    offset(args.source, args.destination, args.centipawns)
