# Does a larger sample or a phase-specific output improve evaluation?

Start with the [second generation](generation-two.md). Keep the 768 inputs, two perspectives, SCReLU, width 128 and 30 epochs on CUDA. Compare two sample sizes with one or eight output layers. The search match uses the original, frozen single-output network throughout.

The larger eight-output model reduced held-out loss by **5.6% overall** and **12.3% on 6–12 pieces** versus the original single-output network. Most of the overall gain was already present with one output on the larger sample. The clearest benefit of eight outputs was in endgames. Equal-time matches are still needed to measure playing strength.

## Prepare the larger sample

Use the same Stockfish 19 executable, teacher weights, classical binary and September 2014 archive as before. Reserve the earlier games and piece placements, including the original pilot. The additional rows come from later games in the archive.

```sh
run=analysis/nnue
next=analysis/g2
out=analysis/g3
py="$run/env/bin/python"
gpu="$next/cuda/bin/python"
mkdir -p "$out"
cat "$run/pilot.jsonl" "$next/million.jsonl" > "$out/excluded.jsonl"
"$py" training/label.py "$run/lichess_db_standard_rated_2014-09.pgn.zst" \
    "$out/extra.jsonl" --teacher "$run/stockfish/stockfish-linux-x86-64-universal" \
    --net "$run/teacher.nnue" --classical "$next/eval_positions.exe" \
    --exclude "$out/excluded.jsonl" --balanced --jobs 6 --count 500000 --nodes 5000 --seed 126
```

Use the original validation split for checkpoint selection in all four configurations. Append only the additional training rows. Reserve the new validation games for model comparisons and the new test games for a single frozen comparison.

```sh
"$py" - "$next/million.jsonl" "$out/extra.jsonl" "$out/larger.jsonl" <<'PY'
import json, sys
with open(sys.argv[3], "x") as dst:
    for path, splits in [(sys.argv[1], {"train", "validation"}), (sys.argv[2], {"train"})]:
        with open(path) as src:
            for line in src:
                if json.loads(line)["split"] in splits:
                    dst.write(line)
PY
```

| Additional split | Games | Positions | 6–12 pieces |
| --- | ---: | ---: | ---: |
| Training | 102,070 | 423,847 | 117,776 |
| Validation | 12,538 | 37,800 | 3,915 |
| Test | 12,690 | 38,353 | 3,863 |

The audit checked every classical score, game split, normalized piece placement and quiet teacher move. Three searches reached depth 245 before the 5,000-node budget. The larger training set contains 1,271,265 positions, plus the unchanged 76,825 validation positions in the same file.

## Fit and compare

The eight linear outputs start from copies of the same initial weights and bias. Select one using the number of pieces on the board, including kings. The ranges are 6–9, 10–12, 13–16, 17–19, 20–22, 23–26, 27–29 and 30–32. Smaller positions share the first bucket. The training data excludes positions with fewer than six pieces.

```sh
for seed in 126 127 128; do
    "$gpu" training/train.py "$next/million.jsonl" "$out/million-phase-$seed" \
        --screlu --phase-buckets --device cuda --seed "$seed"
    "$gpu" training/train.py "$out/larger.jsonl" "$out/larger-single-$seed" \
        --screlu --device cuda --seed "$seed"
    "$gpu" training/train.py "$out/larger.jsonl" "$out/larger-phase-$seed" \
        --screlu --phase-buckets --device cuda --seed "$seed"
    "$py" training/report.py "$out/extra.jsonl" "$out/larger-phase-$seed/model.nnue" \
        --reference "$out/larger-single-$seed/model.nnue" --validation-only
done
```

Reuse the original `million-screlu128-*` models for the smaller single-output control. Training for the same number of epochs gives the larger dataset more optimizer steps. The comparison measures the combined effect of more data and more training work.

`--phase-buckets` requires `--screlu`. The experimental `OXNNUE03` format keeps the `OXNNUE02` header fields, input rows and hidden bias. It stores eight consecutive pairs of output rows, side to move first, followed by eight signed 32-bit output biases. The Python integer reader and engine select one pair and its bias using `max(0, (pieces - 6) * 8 // 27)` on legal boards. The accumulator remains independent of piece count. A capture across a boundary changes which output the engine reads.

## Check the engine against the integer reader

`bin/eval_positions.exe --eval-file FILE` reads one FEN per line and prints integer centipawns for the side to move. Omitting the flag still selects classical evaluation. For each of the three eight-output networks and both original widths at seed 126, the engine matched Python exactly on the first 10,000 original validation positions. These included every piece count from 6 through 32. The 22-position search benchmark reproduced all moves, depths, scores and node counts from the previous build for classical and the frozen single-output network.

The same check on the first 10,000 additional validation positions matched for all six larger exports, again covering every piece count from 6 through 32.

## Original validation games

| Seed | One output | Eight outputs | One, 6–12 pieces | Eight, 6–12 pieces |
| --- | ---: | ---: | ---: | ---: |
| 126 | 0.013520 | 0.013381 | 0.011621 | 0.011052 |
| 127 | 0.013540 | 0.013294 | 0.011733 | 0.010779 |
| 128 | 0.013366 | 0.013354 | 0.011544 | 0.011125 |

The eight-output models had lower loss across all three seeds. Only the overall paired interval for seed 127 excluded zero. On 6–12 pieces, the paired intervals excluded zero for seeds 126 and 127. These games informed checkpoint selection.

We also screened 17 endgame material combinations with at least 70 validation positions. For the original single-output network at seed 126, bishop versus rook (301 positions) and opposite-colored bishops (140 positions) showed excess loss against calibrated classical. Those exploratory intervals did not account for multiple comparisons. We selected both groups for a separate check on the new games.

## Selection on additional validation games

Loss is the mean squared difference between `sigmoid(cp / 200)` for the integer evaluator and Stockfish. Lower is better. We ranked configurations by median loss across the three seeds and fixed the candidate seed at 126 before comparison. The candidate also had to beat the original seed-126 network with a paired 95% interval entirely below zero. Intervals use 5,000 bootstrap samples of whole games, with seed 126.

| Training positions | Outputs | Seed 126 | Seed 127 | Seed 128 | Median |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 847,418 | 1 | 0.013915 | 0.013940 | 0.013987 | 0.013940 |
| 847,418 | 8 | 0.014089 | 0.013963 | 0.014022 | 0.014022 |
| 1,271,265 | 1 | 0.013061 | 0.013157 | 0.013134 | 0.013134 |
| 1,271,265 | 8 | 0.013110 | 0.013078 | 0.013244 | **0.013110** |

The larger eight-output model qualified with a seed-126 difference of −0.000805 [−0.001085, −0.000533] against the original. At the larger sample size, one output scored slightly better for seeds 126 and 128. All three overall intervals comparing output counts included zero.

On the 3,915 endgame positions, eight outputs reduced loss relative to one on the larger sample for every seed:

| Seed | One output | Eight outputs | Paired 95% interval, eight minus one |
| --- | ---: | ---: | ---: |
| 126 | 0.011883 | 0.011213 | [−0.001452, +0.000100] |
| 127 | 0.012101 | 0.011091 | [−0.001809, −0.000226] |
| 128 | 0.012041 | 0.010924 | [−0.002001, −0.000279] |

## Frozen test

We froze the larger eight-output export at seed 126, epoch 30, hidden scale 1,024 and conservative accumulator bound 22,568. We compared this one candidate on the additional test split. We kept the original training-only classical multiplier of 1.575. The CLI above refits the multiplier on the supplied training rows, so use `evaluate` directly to reproduce the fixed calibration:

```sh
PYTHONPATH=training "$py" - "$out/extra.jsonl" "$out/larger-phase-126/model.nnue" \
    "$next/million-screlu128-126/model.nnue" <<'PY'
import json, sys
from pathlib import Path
from report import evaluate, load
with open(sys.argv[1]) as src:
    rows = [row for row in map(json.loads, src) if row["split"] == "test"]
print(json.dumps(evaluate(rows, load(Path(sys.argv[2])), 1.575, load(Path(sys.argv[3]))), indent=2))
PY
```

| Positions | Count | Classical | Calibrated | Original | Larger, eight outputs | Paired 95% interval vs original |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| All | 38,353 | 0.024402 | 0.020757 | 0.014175 | **0.013379** | [−0.001076, −0.000499] |
| 6–12 pieces | 3,863 | 0.015684 | 0.013203 | 0.012502 | 0.010961 | [−0.002504, −0.000647] |
| 13–24 pieces | 19,619 | 0.023215 | 0.019179 | 0.014374 | 0.013730 | [−0.001063, −0.000219] |
| 25–32 pieces | 14,871 | 0.028233 | 0.024802 | 0.014346 | 0.013544 | [−0.001186, −0.000423] |

Across 12,690 games, the paired intervals were [−0.011528, −0.010510] against raw classical and [−0.007930, −0.006822] against calibrated classical. On the 2,198 games contributing endgames, the respective intervals were [−0.005899, −0.003620] and [−0.003443, −0.001128].

| Endgame | Positions | Games | Calibrated | Original | Larger, eight outputs | Paired 95% interval vs original |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Bishop vs rook | 124 | 71 | 0.021127 | 0.024017 | 0.018251 | [−0.011092, −0.001405] |
| Opposite-colored bishops | 93 | 39 | 0.021565 | 0.023147 | 0.020530 | [−0.009392, +0.003287] |

Neither suspected weakness of the original network against calibrated classical was conclusive on the new validation or test games at seed 126. The larger network improved on the original in bishop versus rook. Opposite-colored bishops remain uncertain. Raw classical recorded 0.014479 there, but the interval for the larger model minus raw classical was [−0.001435, +0.013778]. Rook-only endings also deserve caution: the larger network had slightly higher loss than the original (0.011800 vs 0.011443), with an interval spanning zero. These subgroup intervals have no multiple-comparison adjustment.

### SHA-256 identifiers

| Artifact | SHA-256 |
| --- | --- |
| Additional sample | `39b5b66f7fec82ea9d2a42df7b90a6bd343c0137ebab88a4f68fb36de1de570d` |
| Combined training and original validation | `0ac98f6fe1ae76e8e82fbdd682b1c7fcc026afebbdbafb6efcb567d3b2bed930` |
| Original single-output control | `48d8064de16911925a8f77a507d783d0821eca917f88717e6448c00bfd7bf226` |
| Frozen larger eight-output candidate | `ed7fbfdb3230cf2f78f4d3f713065287c7024363884bedb37ff5f99583c5f74f` |
