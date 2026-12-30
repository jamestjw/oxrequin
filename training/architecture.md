# How OxRequin evaluates a position with NNUE

The [`.nnue` binary format](binary-format.md) maps the weights and biases in these diagrams to byte offsets in the bundled network.

The September model (`OXNNUE03`) beat classical at [5+0.05](file-reflection.md#short-time-control-match) and [30+0.3](file-reflection.md#long-time-control-confirmation). The October model (`OXNNUE04`) [beat September at 5+0.05](interpolation.md#head-to-head-match). Both use the same network shape during training. The October converter precomputes an output for each piece count. Classical evaluation remains the default when [EvalFile](../UCI.md) is empty.

| Model | Training positions | Stored outputs | Maximum accumulator bound |
| --- | ---: | ---: | ---: |
| September | 1,271,265 | 8 | 24,983 |
| October | 1,695,298 | 27 | 29,497 |
| November | 3,009,026 | 27 | 30,164 |
| [December](december.md) | 5,126,662 | 27 | 22,429 |

The bundled [Test80 network](test80.md) has 512 hidden units per view and 27 outputs. Its
maximum accumulator bound is 21,405. We trained it on 4,800,380,928 examples, including
repeats, and did not reflect files.

The diagrams show the older networks, which have 128 hidden units per view and 256
activations. Test80 has 512 hidden units per view and 1,024 activations.

## From training to search

```mermaid
flowchart TB
    rows["Quiet positions with Stockfish scores"] --> aug["Random file reflection during training<br/>Only without castling rights"]
    aug --> fit["Train shared features and eight phase outputs"]
    fit --> quant["Quantize weights and biases"]
    quant --> step["September export<br/>8 piece-count ranges"]
    quant --> convert["October through December<br/>Interpolate between range centers"]
    convert --> table["27 precomputed outputs<br/>6 through 32 pieces"]
```

Both models evaluate the actual board once per uncached score. Only the selected output pair participates in the dot products.

```mermaid
flowchart TB
    board["Board at the current search ply"]
    board --> white["White view<br/>Original pieces and squares"]
    board --> black["Black view<br/>Swap colors and reverse ranks"]
    white --> shared["Shared feature table<br/>768 rows × 128 weights + 128 biases"]
    black --> shared
    shared --> wa["White accumulator<br/>128 signed 16-bit sums"]
    shared --> ba["Black accumulator<br/>128 signed 16-bit sums"]
    wa --> act["SCReLU on each sum<br/>Clip to 0…F, then square"]
    ba --> act
    act --> order["256 activations<br/>Side to move first, opponent second"]
    order --> dot["One linear output<br/>Two 128-term dot products + bias"]
    count["Piece count including kings<br/>Select 1 of 8 or 27 weight pairs"] --> dot
    dot --> cp["Rescale and round<br/>Centipawns for the side to move"]
    cp --> search["Static evaluation<br/>Alpha-beta and quiescence search"]
```

## What changes after a move?

Each occupied square selects one row per view. The row index is `64 × piece + square`, with pieces ordered pawn, knight, bishop, rook, queen, king for White, then Black. Squares run from `a1 = 0` to `h8 = 63`. For example, a white pawn on e2 selects row 12 in the White view and row 436 (a black pawn on e7) in the Black view.

At the root, each search worker starts both accumulators at the shared bias and adds all active rows. Below the root, the worker records positions by ply. When search needs an uncached evaluation, it copies the last ready sums forward one ply at a time, subtracting removed rows before adding new ones. A sibling starts from its parent. A null move changes the order of the two views without changing their sums.

```mermaid
flowchart LR
    parent["Parent sums"] --> copy["Copy both views"]
    copy --> remove["Subtract e2 / e7"]
    remove --> add["Add e4 / e5"]
    add --> child["Child sums<br/>Black moves next"]
```

The example shows `e2e4`. The pair in each box gives the White and Black views of the same pawn. Both accumulators retain their **unclipped** values so later moves can undo earlier contributions. The exporter bounds every sum by the absolute bias plus the 32 largest absolute row weights for that unit.

## How the score reaches search

September's eight piece-count ranges are **2–9, 10–12, 13–16, 17–19, 20–22, 23–26, 27–29 and 30–32**. October indexes its [precomputed table](interpolation.md) with `max(0, pieces - 6)`. For example, a capture from eleven to ten pieces leaves September in the same range and changes October's output. Neither model needs to rebuild its hidden sums. Positions below six pieces share the first output; training began at six.

The [network header](binary-format.md#header) gives the accumulator scale `F`.
December and Test80 use 512. October and November use 1024.
For each sum `x`, the engine computes `a(x) = clamp(x, 0, F)²`.
The engine uses wide integers to compute the score:

```text
raw = F × output_bias + dot(a(us), weights_us) + dot(a(them), weights_them)
cp  = round(200 × raw / (F² × 4096))
```

Ties round away from zero. The engine converts 100 centipawns to 208 internal units and caps the magnitude below the tablebase win range. The position cache stores a White-relative score. Search reads it from the side to move's perspective. The sigmoid used to train against Stockfish is absent from inference.

See [the trainer](train.py), [integer reference](network.py), [accumulator stack](../lib/nnue.ml), [C kernels](../lib/nnue_stubs.c) and [search integration](../lib/search.ml).
