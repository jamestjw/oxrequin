# Test80 NNUE results

The Docker image evaluates positions with the
[Test80 network](../networks/oxrequin.nnue). It has 512 hidden units per
perspective and replaces [December](december.md), which has 128.
We also trained Test80 networks with 128 and 256 hidden units.

All three learned from games that Leela Chess Zero played against itself.
December learned from human games. The Test80 networks use SCReLU and
27 [interpolated outputs](interpolation.md), as December does. `v0.1.35`
loads them without code changes.

To train the networks yourself, follow
[Reproduce the Test80 networks](reproduce-test80.md).

## Match results

Test80 512 scored **78.75%** against December in 520 games at `10+0.1`.
The estimated gain is **+228 ± 31 Elo**.

| Candidate vs control | Clock | Openings | Wins | Losses | Draws | Conventional Elo (95%) | Ptnml(0-2) |
| --- | --- | --- | ---: | ---: | ---: | ---: | --- |
| Test80 512 vs December | 10+0.1 | Held out | 344 | 45 | 131 | +228 ± 31 | [2, 20, 37, 79, 122] |
| Test80 512 vs December, four threads | 3+0.03 | Held out | 183 | 39 | 78 | +182 ± 32 | [1, 4, 45, 50, 50] |
| Test80 512 vs December, with tablebases | 5+0.05 | Held out | 262 | 29 | 109 | +231 ± 29 | [0, 7, 29, 88, 76] |
| Test80 256 vs December | 10+0.1 | Held out | 449 | 68 | 283 | +180 ± 20 | [4, 22, 92, 153, 129] |
| Test80 512 vs Test80 256 | 5+0.05 | Development | 302 | 159 | 523 | +51 ± 14 | [9, 86, 189, 169, 39] |
| Test80 256 vs Test80 128 | 5+0.05 | Development | 239 | 59 | 248 | +119 ± 21 | [5, 20, 86, 114, 48] |
| Test80 128 vs December | 5+0.05 | Development | 354 | 163 | 189 | +96 ± 23 | [19, 49, 101, 90, 94] |

Both sides ran the same `v0.1.35` executable with a 32 MB hash table. They used
one thread unless the table says otherwise. We played each opening twice, with
colors reversed. No game ended by a time loss, a crash, or an illegal move.

Only the match marked "with tablebases" used the Syzygy files. It ran the engine
from the released Docker image. We built the engine for the other matches without
tablebase support.

The openings come from [`balanced-2000.epd`](../bin/balanced-2000.epd):

- **Development.** These matches used the first 1,500 openings, with seeds 403,
  402, and 401. Each match stopped when a sequential probability ratio test
  accepted a gain of 5 normalized Elo over zero. Both error rates were 5%. An
  early stop can inflate the estimate.
- **Held out.** These matches used the last 500 openings, with seeds 503, 504,
  505, and 502. We fixed the number of games before each match started. A network
  passed if its whole 95% interval was above zero.

We planned 400 pairs for the main match of Test80 512. We cut that to 260 before
the first game, because our time was limited.

We also started Test80 128 against December at `10+0.1`. We stopped that match
when Test80 256 beat Test80 128. The score was +92 ± 31 Elo after 300 games.

We have not tested these networks with a longer clock.

## Search speed

A wider network takes longer to evaluate a position. We searched ten held-out
openings for one second each and repeated the run three times. The engine used one
thread. Other matches ran on the same machine.

| Network | Median positions per second | Mean depth |
| --- | ---: | ---: |
| December | 2,071,000 | 15.5 |
| Test80, 256 units | 1,826,000 | 15.2 |
| Test80, 512 units | 1,605,000 | 14.9 |

At depth 12 without tablebases, December solves all 14
[tactical positions](../test/fixtures/tactics.epd). Test80 512 solves 13. It finds
the rook promotion in the Saavedra study at depth 13, and December finds it at
depth 2.

## Training data

The networks contain information from Stockfish's
[master binpacks](https://huggingface.co/datasets/official-stockfish/master-binpacks/tree/1e095a758c630bc58d0b6dac4da44fcd38ac89c2),
which are available under the
[Open Database License (ODbL) 1.0](https://opendatacommons.org/licenses/odbl/1-0/).
We used one file, `test80-2022-08-aug-16tb7p.v6-dd.min.binpack`. Test80 is a training
run of Leela Chess Zero. The Stockfish project
[converts its data](https://robotmoon.com/nnue-training-data/) to the binpack format.

We kept a position if it met all of these conditions:

- It occurs at ply 16 or later.
- It has 6 to 32 pieces.
- The side to move is not in check.
- The recorded move is not a capture or a promotion. Castling is allowed.
- The absolute score is at most 10,000 internal units.

We kept these positions out of training:

- 623,958 distinct positions from the first three binpack chunks, after the filter
- December's 191,723 validation positions and 190,641 test positions
- 3,058 quiet positions from our bots' games

The loader compares piece placements from the side to move's perspective. It
ignores castling rights, en passant, and clocks, because the network cannot see
them. The binpack does not identify games, so positions from one game can occur in
both the training data and the held-out data.

## Training settings

We trained with [Bullet](https://github.com/jw1912/bullet/tree/70eebb8db94f873a35cfe9e6b617cece8a3ea2ec),
an NNUE trainer written in Rust, on an RTX 4070 Ti. Bullet reads binpacks and
streams them from disk. Our [`train.py`](train.py) reads JSONL and keeps every
position in GPU memory, at 1,536 bytes per position. The 12 GB card has room for
about 8 million positions. We estimate that our filter keeps about 2 billion positions
of the Test80 file.

Each network started from random weights with seed 126. A second run gives a
similar network, not an identical file. Three threads decode the data in parallel,
and the loader takes its shuffle seed from the clock.

- **Inputs.** Both perspectives share 768 piece-square inputs. For Black, we swap
  colors and flip ranks.
- **Outputs.** The eight training outputs use the same piece-count ranges as December.
- **Loss.** We minimized the mean squared error between the sigmoid of the network
  output and `sigmoid(score / 400)`. The score is in binpack internal units. Game
  results had no weight.
- **Optimizer.** We used AdamW with Bullet's defaults. The learning rate fell from
  0.0015 to 0.00006 on a cosine schedule.
- **Length.** A superbatch is 6,104 batches of 8,192 positions. The loader starts
  the file again when it reaches the end, so the counts below include repeats.

| Hidden units | Superbatches | Training examples | Last superbatch loss |
| ---: | ---: | ---: | ---: |
| 128 | 24 | 1,200,095,232 | 0.012564 |
| 256 | 96 | 4,800,380,928 | 0.011381 |
| 512 | 96 | 4,800,380,928 | 0.010451 |

We used the last checkpoint of each network. Test80 256 and Test80 512 differ only in
width. Test80 256 also trained for four times as long as Test80 128, so we cannot say
how much of its gain comes from width.

## Export and checks

The search margins depend on the scale of the scores. We multiplied the output
weights and biases of each network by one number, so that its scores spread as
widely as December's. The spread is the standard deviation of `sigmoid(cp / 200)` on
December's validation positions, which is 0.39243785 for December. We did not add an
offset.

The [exporter](export_test80.py) [quantizes](network.py) the weights and
[interpolates](interpolate.py) the eight outputs to 27. All three
[`OXNNUE04` files](binary-format.md) use accumulator scale 512. The accumulator bound
adds the bias and the 32 largest absolute input weights of a neuron. It must be at
most 32,767.

| Hidden units | Multiplier | Final standard deviation | Accumulator bound | File size in bytes |
| ---: | ---: | ---: | ---: | ---: |
| 128 | 1.4284474975938792 | 0.39243763 | 32,496 | 210,824 |
| 256 | 1.3647286430714303 | 0.39243701 | 20,892 | 421,512 |
| 512 | 1.2910921888033045 | 0.39243748 | 21,405 | 842,888 |

We checked each network on the first 2,048 December validation positions. They cover
all 27 piece counts, and Black is to move in 995 of them.

- Before scaling, Bullet and NumPy differed by at most 0.00000154 network units at
  width 128, 0.00000247 at width 256, and 0.00000228 at width 512.
- After export, Python and `bin/eval_positions.exe` from `v0.1.35` gave the same
  integer score for every position.

## Prediction results

Test80 128 and Test80 256 predict human games worse than December does. Test80 512
almost matches December. All three predict the held-out engine games better, and they
favor the side to move less.

| Measure | Positions | December | Test80, 128 | Test80, 256 | Test80, 512 |
| --- | ---: | ---: | ---: | ---: | ---: |
| December test loss | 190,641 | 0.01027836 | 0.01244384 | 0.01122344 | 0.01031200 |
| Test80 loss | 623,958 | 0.02373613 | 0.01489529 | 0.01326588 | 0.01173764 |
| Mean error on quiet bot positions | 3,058 | +96.76 cp | +16.21 cp | +15.28 cp | +10.70 cp |

Both losses are the mean squared error after `sigmoid(cp / 200)`. The December targets
are Stockfish 19 scores in centipawns. The Test80 targets are `sigmoid(score / 400)`, as
in training, so the match with centipawns is approximate.

The last row is the static evaluation minus a reference search score. Both scores are
positive when they favor the side to move. We kept a position if it met all of these
conditions:

- It has 6 to 32 pieces.
- The side to move is not in check.
- The reference score is within 300 cp of zero.
- Neither player can capture a more valuable piece or an undefended piece.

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
