# How OxRequin evaluates a position with NNUE

This is the `OXNNUE03` network that [passed the 5+0.05 match](file-reflection.md#short-time-control-match). It learned from 1,271,265 positions with random file reflection during training. In search it scores the actual board once, using two perspectives and one of eight outputs. Classical evaluation remains the default when [EvalFile](../UCI.md) is empty.

```mermaid
flowchart TB
    board["Board at the current search ply"]
    board --> white["White view<br/>Original pieces and squares"]
    board --> black["Black view<br/>Swap colors and reverse ranks"]
    white --> shared["Shared feature table<br/>768 rows × 128 weights + 128 biases"]
    black --> shared
    shared --> wa["White accumulator<br/>128 signed 16-bit sums"]
    shared --> ba["Black accumulator<br/>128 signed 16-bit sums"]
    wa --> act["SCReLU on each sum<br/>Clip to 0…1024, then square"]
    ba --> act
    act --> order["256 activations<br/>Side to move first, opponent second"]
    order --> dot["One linear output<br/>Two 128-term dot products + bias"]
    count["Piece count including kings<br/>Select 1 of 8 weight pairs"] --> dot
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

The example shows `e2e4`. The pair in each box gives the White and Black views of the same pawn. Both accumulators retain their **unclipped** values so later moves can undo earlier contributions. The exporter bounds every sum by the absolute bias plus the 32 largest absolute row weights for that unit. This network's maximum bound is 24,983.

## How the score reaches search

The eight piece-count ranges are **2–9, 10–12, 13–16, 17–19, 20–22, 23–26, 27–29 and 30–32**. Positions below six pieces share the first output; training began at six. A capture from ten to nine pieces switches the output weights without rebuilding the hidden sums. The matched network uses a single range at a time.

For hidden scale `F = 1024`, let `a(x) = clamp(x, 0, F)²`. The engine computes the following with wide integer arithmetic:

```text
raw = F × output_bias + dot(a(us), weights_us) + dot(a(them), weights_them)
cp  = round(200 × raw / (F² × 4096))
```

Ties round away from zero. The engine converts 100 centipawns to 208 internal units and caps the magnitude below the tablebase win range. The position cache stores a White-relative score. Search reads it from the side to move's perspective. The sigmoid used to train against Stockfish is absent from inference.

See [the trainer](train.py), [integer reference](network.py), [accumulator stack](../lib/nnue.ml), [C kernels](../lib/nnue_stubs.c) and [search integration](../lib/search.ml).
