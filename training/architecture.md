# How OxRequin evaluates a position with NNUE

This page describes the bundled [Test80 network](test80.md). It has 512 hidden units per view
and 27 outputs. The [binary format](binary-format.md) gives the byte offset of each weight.
The engine uses classical evaluation when [`EvalFile`](../UCI.md#evaluation) is empty.

## From training to search

```mermaid
flowchart TB
    rows["Quiet positions with Leela scores"] --> fit["Train shared features and eight outputs"]
    fit --> quant["Quantize weights and biases"]
    quant --> convert["Interpolate between range centers"]
    convert --> table["27 precomputed outputs<br/>6 through 32 pieces"]
```

When the engine needs a static score and has no cached value, it selects one
output based on the number of pieces on the board.

```mermaid
flowchart TB
    board["Board at the current search ply"]
    board --> white["White view<br/>Original pieces and squares"]
    board --> black["Black view<br/>Swap colors and reverse ranks"]
    white --> shared["Shared feature table<br/>768 rows × 512 weights + 512 biases"]
    black --> shared
    shared --> wa["White accumulator<br/>512 signed 16-bit sums"]
    shared --> ba["Black accumulator<br/>512 signed 16-bit sums"]
    wa --> act["SCReLU on each sum<br/>Clip to 0…S, then square"]
    ba --> act
    act --> order["1,024 activations<br/>Side to move first, opponent second"]
    order --> dot["One linear output<br/>Two 512-term dot products + bias"]
    count["Piece count including kings<br/>Select 1 of 27 weight pairs"] --> dot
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

## Choose the output

The trainer fits eight outputs, one for each range of piece counts: **6–9, 10–12, 13–16, 17–19,
20–22, 23–26, 27–29, and 30–32**. With only eight outputs, the score can jump when a capture
crosses a range boundary. The exporter therefore turns them into 27, one for each count from 6
through 32:

1. It places each output at the middle of its range: 7.5, 11, 14.5, 18, 21, 24.5, 28, and 31 pieces.
2. For each piece count, it interpolates between the two nearest outputs. With 19 pieces, it takes
   two thirds of the 18-piece output and one third of the 21-piece output.
3. Below 7.5 and above 31 pieces, it uses the nearest output.

The engine reads output `max(0, pieces - 6)`. Positions below six pieces share the first
output, because training began at six. A change of output does not change the accumulators.

## How the score reaches search

The [network header](binary-format.md#header) gives the accumulator scale `S`, which is 512
for the bundled network. For each sum `x`, the engine computes `a(x) = clamp(x, 0, S)²`.
The engine uses wide integers to compute the score:

```text
raw = S × output_bias + dot(a(us), weights_us) + dot(a(them), weights_them)
cp  = round(200 × raw / (S² × 4096))
```

Ties round away from zero. The engine converts 100 centipawns to 208 internal units and caps the magnitude below the tablebase win range. The position cache stores a White-relative score. Search reads it from the side to move's perspective. Training compares scores after a sigmoid. The engine does not apply one.

See [the trainer](train_test80.py), [integer reference](network.py), [accumulator stack](../lib/nnue.ml), [C kernels](../lib/nnue_stubs.c) and [search integration](../lib/search.ml).
