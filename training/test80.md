# Test80 NNUE results

We trained three networks on quiet positions from engine games. The
128-unit network keeps [December's architecture](december.md). The
other two have 256 and 512 hidden units per perspective. All three use
SCReLU and 27 [interpolated outputs](interpolation.md).
OxRequin `v0.1.35` loads all three files without changes. The Docker image
uses the [512-unit network](../networks/oxrequin.nnue).

## Match results

With 512 hidden units, Test80 scored **78.75%** against December in 520 games
at `10+0.1`. The estimated gain was **+228 ± 31 Elo**.

| Candidate vs control | Clock | Openings | Wins | Losses | Draws | Conventional Elo (95%) | Ptnml(0-2) |
| --- | --- | --- | ---: | ---: | ---: | ---: | --- |
| Test80 512 vs December | 10+0.1 | Held out | 344 | 45 | 131 | +228 ± 31 | [2, 20, 37, 79, 122] |
| Test80 512 vs December, four threads | 3+0.03 | Held out | 183 | 39 | 78 | +182 ± 32 | [1, 4, 45, 50, 50] |
| Test80 512 vs December, with tablebases | 5+0.05 | Held out | 262 | 29 | 109 | +231 ± 29 | [0, 7, 29, 88, 76] |
| Test80 256 vs December | 10+0.1 | Held out | 449 | 68 | 283 | +180 ± 20 | [4, 22, 92, 153, 129] |
| Test80 512 vs Test80 256 | 5+0.05 | Development | 302 | 159 | 523 | +51 ± 14 | [9, 86, 189, 169, 39] |
| Test80 256 vs Test80 128 | 5+0.05 | Development | 239 | 59 | 248 | +119 ± 21 | [5, 20, 86, 114, 48] |
| Test80 128 vs December | 5+0.05 | Development | 354 | 163 | 189 | +96 ± 23 | [19, 49, 101, 90, 94] |

Both sides ran identical `v0.1.35` executables with a 32 MB hash table. They used
one thread unless the table says otherwise. We played each opening twice with
colors reversed. Only the match marked with tablebases used the Syzygy files,
with the engine from the released Docker image. We built the engine for the
other matches without tablebase support. No game ended by a time loss, a crash or an illegal move.

The three matches at `5+0.05` used the first 1,500
[development openings](../bin/balanced-2000.epd) with seeds 403, 402 and 401.
Each stopped when a sequential probability ratio test accepted a gain of
5 normalized Elo against zero, with both error rates at 5%. Stopping early
can inflate the estimates.

The four matches on held-out openings used the last 500 openings of the same
file with seeds 503, 504, 505 and 502. We fixed their lengths before the first game
and did not stop them early. We chose 260 pairs instead of 400 for the 512-unit
network because of the time available. The interval had to stay above zero.

We stopped another match, Test80 128 against December at `10+0.1`, once
the 256-unit network had beaten it. It stood at +92 ± 31 after 300 games.
We have not tested these networks at a longer clock.

A wider network takes longer to evaluate. We searched ten held-out openings
three times for one second each with one thread on an otherwise busy machine.

| Network | Median positions per second | Mean depth |
| --- | ---: | ---: |
| December | 2,071,000 | 15.5 |
| Test80, 256 units | 1,826,000 | 15.2 |
| Test80, 512 units | 1,605,000 | 14.9 |

At depth 12 without tablebases, December solves all 14
[tactical positions](../test/fixtures/tactics.epd) and Test80 512 solves 13. It
finds the rook promotion in the Saavedra study at depth 13. December finds it
at depth 2.

## Training data

These networks contain information from the Stockfish team's
[master binpacks](https://huggingface.co/datasets/official-stockfish/master-binpacks/tree/1e095a758c630bc58d0b6dac4da44fcd38ac89c2).
The database is available under the
[Open Database License (ODbL) 1.0](https://opendatacommons.org/licenses/odbl/1-0/).
We used `test80-2022-08-aug-16tb7p.v6-dd.min.binpack`.

We kept positions from ply 16 with 6 to 32 pieces. The side to move
could not be in check. We excluded captures, promotions and scores
above 10,000 internal units in absolute value. Castling was allowed.
We used the score from the side to move's perspective.

We reserved the first three complete binpack chunks. They gave us
623,958 distinct inputs after filtering. We also reserved December's
191,723 validation and 190,641 test positions and 3,058 quiet positions
from our bots' games. The loader excluded these inputs throughout training.
It compared piece placements from the side to move's perspective.
It ignored castling rights, en passant and clocks, just as the network does.
The binpack has no game IDs. Different positions from a game may fall
in different splits.

## Training settings

We used [Bullet](https://github.com/jw1912/bullet/tree/70eebb8db94f873a35cfe9e6b617cece8a3ea2ec)
with `sfbinpack` 0.6.4 on an RTX 4070 Ti. We initialized all three networks
from scratch with seed 126. Training is not deterministic. Three threads
decode chunks in parallel and the loader seeds its shuffle from the clock.
We gave the loader a 192 MiB buffer and used one thread to prepare batches.

The two perspectives share 768 piece-square inputs. For Black, we swap
colors and flip ranks. The eight training outputs use the same piece-count
ranges as December. We minimized mean squared error between the sigmoid
of the network output and `sigmoid(binpack score / 400)`. We gave game
results zero weight. The scores are in Stockfish internal units.

We used AdamW with Bullet's defaults. The learning rate followed a cosine
schedule from 0.0015 to 0.00006. Each superbatch had 6,104 batches of
8,192 positions. The loader starts over when it reaches the end of the file.
The counts include repeats. We saved every second superbatch and used
the last checkpoint for each width.

| Hidden units | Superbatches | Training examples | Last superbatch loss |
| ---: | ---: | ---: | ---: |
| 128 | 24 | 1,200,095,232 | 0.012564 |
| 256 | 96 | 4,800,380,928 | 0.011381 |
| 512 | 96 | 4,800,380,928 | 0.010451 |

We trained the 256-unit and 512-unit networks with the same data, seed
and schedule. That comparison isolates width. From 128 to 256 units we
also quadrupled the training length, so we cannot separate the two effects.

## Export and checks

We fitted one multiplier per network to keep the scale used by search.
We first exported with multiplier 1. On December's validation positions
we scaled these scores until the standard deviation of `sigmoid(cp / 200)`
matched December's 0.39243785. We then multiplied all eight output weight
pairs and their biases by that factor. We fitted no offset.

The [exporter](export_test80.py) reads Bullet's column-major floats.
It transposes the output matrix, [quantizes the network](network.py)
and [interpolates](interpolate.py) the eight outputs to 27.
All three [OXNNUE04 files](binary-format.md) use accumulator scale 512.
The accumulator bounds include the bias and the 32 largest absolute
input weights per neuron. They must fit within 32,767.

| Hidden units | Multiplier | Final standard deviation | Accumulator bound | File size in bytes |
| ---: | ---: | ---: | ---: | ---: |
| 128 | 1.4284474975938792 | 0.39243763 | 32,496 | 210,824 |
| 256 | 1.3647286430714303 | 0.39243701 | 20,892 | 421,512 |
| 512 | 1.2910921888033045 | 0.39243748 | 21,405 | 842,888 |

We checked the first 2,048 December validation positions. These cover
all 27 piece counts and include 995 positions with Black to move.
Before scaling and interpolation, the largest difference between Bullet
and NumPy was 0.00000154 network units at width 128, 0.00000247 at
width 256 and 0.00000228 at width 512. After export, Python and
`bin/eval_positions.exe` from `v0.1.35` agreed exactly on every integer
score for all three networks.

## Offline results

The 128-unit and 256-unit networks predict human games worse than December.
The 512-unit network almost matches it. All three predict the held-out engine
games better and reduce the bias toward the side to move.

| Measure | Positions | December | Test80, 128 | Test80, 256 | Test80, 512 |
| --- | ---: | ---: | ---: | ---: | ---: |
| December test loss | 190,641 | 0.01027836 | 0.01244384 | 0.01122344 | 0.01031200 |
| Test80 loss | 623,958 | 0.02373613 | 0.01489529 | 0.01326588 | 0.01173764 |
| Mean error on quiet bot positions | 3,058 | +96.76 cp | +16.21 cp | +15.28 cp | +10.70 cp |

For each network we measured mean squared error after `sigmoid(cp / 200)`.
The human targets use Stockfish 19 scores in centipawns. The Test80 targets
use the same divisor of 400 internal units as training. That divisor
sets the scale of the loss. The conversion to centipawns is approximate.

For the bots we subtracted the reference search score from the static
evaluation. Both scores favor the side to move when positive. We kept
positions with 6 to 32 pieces, no check and a reference score within
300 cp of zero. We rejected a position if either player could capture
a more valuable piece or take an undefended piece. We tested the opponent
by passing the turn.

## Reproduce the runs

Run these commands from the repository root on Linux. We used Python 3.12,
Rust 1.95, CUDA 12.8 and the project's OxCaml switch. Set `CUDA_PATH` to
the CUDA toolkit directory. Use a fresh output directory.

```sh
set -eu
run=analysis/test80
mkdir -p "$run/data"
uv venv --python 3.12 "$run/env"
py="$run/env/bin/python"
uv pip install --python "$py" chess==1.11.2 numpy==2.2.6 pydantic==2.12.5 zstandard==0.23.0
env -i HOME="$HOME" PATH="$PATH" opam exec --switch=5.4.0+ox -- \
    dune build --profile release bin/eval_positions.exe
git show v0.1.35:networks/oxrequin.nnue > "$run/december.nnue"

file=test80-2022-08-aug-16tb7p.v6-dd.min.binpack
data="$run/data/$file"
revision=1e095a758c630bc58d0b6dac4da44fcd38ac89c2
curl -fL "https://huggingface.co/datasets/official-stockfish/master-binpacks/resolve/$revision/$file" -o "$data"
sha256sum -c <<EOF
0d22957b8d4f0f8e6f2913be7b744b2dab5178c3563e0f916312d0d94c28b92b  $data
7fdd6a4285b5ac8ad835c240f604170c104bd4ba6a25290d12cb6d66416efee8  $run/december.nnue
EOF
```

Build [the trainer](ox.rs) as a Bullet example. The pinned `Cargo.lock`
selects `sfbinpack` 0.6.4.

```sh
git clone https://github.com/jw1912/bullet "$run/bullet"
git -C "$run/bullet" checkout --detach 70eebb8db94f873a35cfe9e6b617cece8a3ea2ec
mkdir -p "$run/bullet/crates/bullet_lib/examples"
cp training/ox.rs "$run/bullet/crates/bullet_lib/examples/ox.rs"
export LD_LIBRARY_PATH="$CUDA_PATH/lib64:${LD_LIBRARY_PATH:-}"
cargo build --locked --manifest-path "$run/bullet/Cargo.toml" \
    --release -p bullet_lib --features cuda --example ox
ox="$run/bullet/target/release/examples/ox"
```

The original evaluation samples are separate from this repository.
Put the [December sample](december.md#training-data) in `analysis/december.jsonl`.
Use the labels from the December archive alone.
Put the bot sample in `analysis/bots.json`. It is an array of rows
`[fen, reference_cp, piece_count, december_cp, stockfish_static_cp]`.
The [preparation script](prepare_test80.py) uses only the first three fields.
Without that file, omit its checksum and `--bots analysis/bots.json`.
That also omits the bot exclusions and bias measurement.

```sh
sha256sum -c <<EOF
33105f6a7274aafbde16c06b7d2420cffedc54e3adb394bdf9630003de05a0d0  analysis/december.jsonl
6c085f1627a38f0a085a8760c83fab2681bfa455789bb9ea00d388454de19b27  analysis/bots.json
EOF
"$py" training/prepare_test80.py analysis/december.jsonl "$run" --bots analysis/bots.json
"$ox" reserve "$run" "$data"
for width in 128 256 512; do
    "$ox" train "$run" "$data" "$width"
    case "$width" in
        128) last=24 ;;
        256|512) last=96 ;;
    esac
    checkpoint="$run/checkpoints/test80-w$width-$last"
    "$ox" verify "$run" "$checkpoint" "$width"
    "$py" training/export_test80.py "$checkpoint/raw.bin" "$run/test80-w$width.nnue" \
        --december "$run/december.nnue" --samples "$run"
done
```

To repeat just the conversion with the original raw checkpoints, use
the fitted multipliers below. This step needs neither CUDA nor the samples.
Fit fresh multipliers after retraining.

```sh
"$py" training/export_test80.py "$run/checkpoints/test80-w128-24/raw.bin" \
    "$run/replay-128.nnue" --multiplier 1.4284474975938792
"$py" training/export_test80.py "$run/checkpoints/test80-w256-96/raw.bin" \
    "$run/replay-256.nnue" --multiplier 1.3647286430714303
"$py" training/export_test80.py "$run/checkpoints/test80-w512-96/raw.bin" \
    "$run/replay-512.nnue" --multiplier 1.2910921888033045
```

## SHA-256 checksums

| Artifact | Digest |
| --- | --- |
| December | `7fdd6a4285b5ac8ad835c240f604170c104bd4ba6a25290d12cb6d66416efee8` |
| Test80, 128 units | `60f967b5f3b5f1bd4189689c24ffbde9b67d41428a0deb0988da1faaa376d11d` |
| Test80, 256 units | `3f3e403acec4122aa586c1ceeec77576a5a7b7541ea7ded4ef9f0449d3f7138e` |
| Test80, 512 units | `442ca6baba7d7d1fe7457fc87961f080d5f16ac41dd23a4c465a53193e422f5b` |
| Bullet raw, 128 units | `228bb246cb3a78e79036923f80493a94c850a3c12339521d57fcf25029c6c838` |
| Bullet raw, 256 units | `76abb73027cfa5e29f3165eb09dc2e6cdb72e65060e6b9fea37ac6525e5c6ead` |
| Bullet raw, 512 units | `d418fa2c43630d5b096896c3696e4636bf557577aac72ff19891eee5c23614e6` |
