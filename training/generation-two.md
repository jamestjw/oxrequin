# Compare the second NNUE generation

SCReLU-128 reduced held-out loss by 30.3% against calibrated classical and 31.5% against the longer-trained pilot. It used the same 768 piece-square inputs and a single linear output. The [3,000-game match](#integrated-engine-match) ended with a positive score and an inconclusive sequential test. We kept classical as the default for that generation.

## Prepare the previous network

Follow the [pilot instructions](README.md) first. Keep the original dataset, network, teacher and batch evaluator. The following paths assume that the pilot lives in `analysis/nnue`. Run from the repository root.

```sh
run=analysis/nnue
next=analysis/g2
py="$run/env/bin/python"
sf="$run/stockfish/stockfish-linux-x86-64-universal"
mkdir -p "$next"
"$py" training/train.py "$run/pilot.jsonl" "$next/long-pilot" --seed 126 --epochs 90
"$py" training/report.py "$run/pilot.jsonl" "$next/long-pilot/model.nnue" \
    --reference "$run/model/model.nnue" --validation-only > "$next/long-pilot.json"
```

On the original validation games, extending the schedule reduced integer loss across three seeds. Each run exported the checkpoint with the lowest float validation loss.

| Seed | 30 epochs | 90 epochs | Best epoch in the longer run |
| --- | ---: | ---: | ---: |
| 126 | 0.020133 | 0.018810 | 51 |
| 127 | 0.020291 | 0.018434 | 48 |
| 128 | 0.021098 | 0.018492 | 51 |

Keep seed 126 as the reference. The comparison with calibrated classical scores on the original validation games remained inconclusive. Reserve the next test for the new games.

## Label the new sample

Use the [September 2014 Lichess standard rated archive](https://database.lichess.org/) under CC0. Check the download before starting the labeler.

```sh
archive=lichess_db_standard_rated_2014-09.pgn.zst
curl -fL "https://database.lichess.org/standard/$archive" -o "$run/$archive"
sha256sum -c <<EOF
238085acf009cff4d3c31a2e3bfd4f5a544edd8b1b5dd247a974943c0168176b  $run/$archive
EOF
cp _build/default/bin/eval_positions.exe "$next/eval_positions.exe"
nice -n 8 "$py" training/label.py "$run/$archive" "$next/million.jsonl" \
    --teacher "$sf" --net "$run/teacher.nnue" --exclude "$run/pilot.jsonl" \
    --classical "$next/eval_positions.exe" \
    --balanced --jobs 13 --count 1000000 --nodes 5000 --seed 126
```

Keep a private copy of the classical evaluator. Rebuilding in the same Dune directory can briefly remove the executable while the labeler still needs it.

`--exclude` removes every pilot game and every piece placement seen in the pilot after orientation to the moving side. `--balanced` samples up to 12 random plies per training game and includes the last eight plies as candidates. Sampling starts after ply 16. The sampler keeps candidates with 6 to 12 pieces or at most one pawn of material imbalance. For the other candidates, it keeps a random quarter. It values pawns, knights, bishops, rooks and queens at 1, 3, 3, 5 and 9. Stockfish's quiet-move filter still applies to all candidates.

Validation and test games use up to eight random plies per game without the material filter. Each split uses the same teacher settings as the pilot. The original and new samples come from different months. Compare the frozen networks on the same new positions to account for differences between the samples.

### Dataset checks

| Split | Games | Positions | With 6 to 12 pieces |
| --- | ---: | ---: | ---: |
| Training | 204,111 | 847,418 | 237,240 |
| Validation | 25,257 | 76,825 | 8,245 |
| Test | 24,944 | 75,757 | 8,104 |

The audit verified the input file hashes and split assignments. No game crossed splits. No oriented piece placement appeared twice or matched the pilot, opening book or tactics suite. All one million teacher moves were legal quiet moves from positions outside check. Replaying the classical evaluator reproduced every recorded score.

The 5,000-node setting is a search limit. Four training positions reached Stockfish 19's depth limit of 245 first. Repeating those searches reproduced the moves, scores, depths and node counts. The training-only classical multiplier was 1.575.

```text
ef22bb4fe9e78b3102548cb948ae465d1f2be537546a7f6d5de23974a9e29df5  million.jsonl
615809146995569241d599d19d6ac68e3bbe18df147d9e2d86e0300cb393a9ac  long-pilot/model.nnue
```

## Choose on validation games

Use `--validation-only` until model selection is complete. In the report, `--reference` adds paired comparisons against the earlier integer network on the same positions. It also tightens `passed`. The upper 95% bound for the difference in loss must be negative against each of raw classical, calibrated classical, and the reference. Calibrate classical scores on the new training split only.

On a CUDA 12.8 host, install the CUDA build of PyTorch in a separate environment. For CPU training, keep the original environment and omit `--device cuda`.

```sh
uv venv --python 3.12 "$next/cuda"
gpu="$next/cuda/bin/python"
uv pip install --python "$gpu" chess==1.11.2 zstandard==0.23.0 numpy==2.2.6 \
    torch==2.8.0+cu128 --extra-index-url https://download.pytorch.org/whl/cu128
```

Keep the seed, training data, epochs, and device fixed across variants. Pass `--screlu` to square each hidden activation after clipping it to `[0, 1]`. Both perspectives share the weights and bias. The first half of the output vector sees the side to move.

```sh
data="$next/million.jsonl"
for seed in 126 127 128; do
    "$gpu" training/train.py "$data" "$next/million-crelu128-$seed" --device cuda --seed "$seed" --epochs 30
    "$gpu" training/train.py "$data" "$next/million-screlu128-$seed" --device cuda --seed "$seed" --epochs 30 --screlu
    "$gpu" training/train.py "$data" "$next/million-screlu256-$seed" --device cuda --seed "$seed" --epochs 30 --screlu --width 256
    "$py" training/report.py "$data" "$next/million-screlu128-$seed/model.nnue" \
        --reference "$next/million-crelu128-$seed/model.nnue" --validation-only
    "$py" training/report.py "$data" "$next/million-screlu256-$seed/model.nnue" \
        --reference "$next/million-screlu128-$seed/model.nnue" --validation-only
done
```

Use seed 126 for the candidate. Seeds 127 and 128 check how sensitive the result is to initialization. Prefer width 128 unless 256 consistently improves the paired validation results and justifies the additional search cost. Keep the original 768 inputs and a single output until timed games justify another change.

### Interim checks

The first labeling run stopped after 268,181 positions when a build removed the classical executable. We replayed the candidate stream from the beginning, verified every retained FEN, game ID and split in order and resumed after the last match using an identical private copy of the executable. The commands above start a fresh run.

On these initial rows, seed 126 gave validation losses of 0.016259 for CReLU-128, 0.015255 for SCReLU-128 and 0.015221 for SCReLU-256. The paired interval for widening included zero. These validation positions also occur in the larger run.

In a separate trial we used the PGN result from the side to move (win 1, draw 0.5, loss 0) for the 148,079 training rows with normal game termination. We blended 10% of that result with 90% of the sigmoid target, leaving all other targets unchanged. SCReLU-128 validation loss rose to 0.015349. The paired 95% interval for the change was `[-0.000012, 0.000202]`. We kept the teacher target alone. This trial covers one blend and one seed.

### Full validation results

The nine runs used PyTorch 2.8.0+cu128 on an RTX 4070 Ti. The table shows the exported network's mean squared error against `sigmoid(cp / 200)` on the same 76,825 validation positions. Lower is better.

| Seed | CReLU-128 | SCReLU-128 | SCReLU-256 |
| --- | ---: | ---: | ---: |
| 126 | 0.013890 | 0.013520 | 0.013805 |
| 127 | 0.013727 | 0.013540 | 0.013600 |
| 128 | 0.013590 | 0.013366 | 0.013571 |

Squaring the clipped activation reduced loss at width 128 in all three runs. Each paired 95% interval excluded zero. Widening to 256 increased loss in all three runs, with intervals excluding zero for seeds 126 and 128. We froze SCReLU-128 at seed 126, epoch 30. Its hidden scale is 1024, the conservative accumulator bound is 17,230 and the file occupies 197,408 bytes.

## Evaluate the frozen network

```sh
model="$next/million-screlu128-126/model.nnue"
sha256sum -c <<EOF
48d8064de16911925a8f77a507d783d0821eca917f88717e6448c00bfd7bf226  $model
EOF
"$py" training/report.py "$data" "$model" --reference "$next/long-pilot/model.nnue" > "$next/frozen.json"
```

The hash identifies this particular export. CUDA and CPU training can produce different bytes. The test used 75,757 positions from 24,944 fresh games.

| Positions | Classical | Classical × 1.575 | Longer pilot | SCReLU-128 |
| --- | ---: | ---: | ---: | ---: |
| All | 0.023734 | 0.019918 | 0.020258 | 0.013879 |
| 6–12 pieces | 0.015196 | 0.012717 | 0.017408 | 0.012870 |
| 13–24 pieces | 0.021679 | 0.017418 | 0.019055 | 0.013360 |
| 25–32 pieces | 0.028925 | 0.025333 | 0.022692 | 0.014866 |
| Teacher within 100 cp | 0.011313 | 0.022321 | 0.025795 | 0.019459 |

The paired 95% intervals for candidate loss minus baseline loss were `[-0.010213, -0.009517]` against raw classical, `[-0.006416, -0.005696]` against calibrated classical and `[-0.006705, -0.006045]` against the longer pilot. We resampled whole games 5,000 times for each comparison.

The largest improvement came with 25–32 pieces. With 6–12 pieces the network improved on the pilot and raw classical, but calibrated classical still had slightly lower loss. Raw classical also did better on the subset selected for near-zero teacher scores. That selection favors predictions near zero. Treat these subgroups as exploratory and reserve new test games for further tuning.

## Check accumulator range

SCReLU exports start with `OXNNUE02`. The remaining fields use the [original layout](README.md#read-the-network). Read the width and hidden scale `F` from the header. The loader supports widths 128, 256 and 512. The output scale remains 4096.

The exporter starts at `F = 8192`. For each hidden unit, add the absolute bias to the 32 largest absolute input weights. If any bound exceeds 32767, halve `F` and quantize again. This covers any legal board because it has at most 32 distinct active rows. An incremental implementation must remove all old pieces before adding new ones. The bound applies to the unclipped sums. Keep the reference arithmetic in 32 bits.

For each perspective, clip the sum to `[0, F]` and square it. Take the dot product using 64-bit arithmetic. Add `output_bias * F`, multiply by 200 and divide by `F * F * 4096`. Round to the nearest centipawn with ties away from zero. Before using 16-bit storage, verify the bound against the loaded weights. The original `OXNNUE01` exports have no such guarantee.

## Experimental search results

These measurements used a separate local prototype built from the engine at `2232f82`. The training changes do not add a UCI option, ship weights or modify production search.

Each worker kept two signed 16-bit accumulators per ply. The prototype compared parent and child color occupancies and king squares to identify changed pieces. It applied pending updates when search requested an evaluation. The scalar implementation matched Python on 10,000 validation FENs per width. Checks against full refresh included captures, castling, a Chess960 king-rook swap, promotions, en passant, null moves and sibling branches.

After profiling the scalar version, we tested AVX2 row operations and scoring. The vector version matched the scalar sums and scores in 44,977 checks per width, including 256 seeded walks. All three implementations gave identical moves, scores, depths and nodes on the 22-position release benchmark. Six runs per configuration alternated execution order on a Ryzen 7 7800X3D.

| Evaluator | Nodes | Median CPU seconds | Range |
| --- | ---: | ---: | ---: |
| Classical | 242,522 | 0.190 | 0.187–0.192 |
| Full scalar refresh | 236,703 | 1.754 | 1.723–1.765 |
| Lazy scalar | 236,703 | 0.438 | 0.434–0.448 |
| Lazy AVX2 | 236,703 | 0.194 | 0.193–0.198 |

Both engines solved all 14 tactical fixtures at depth 7. Both used the 145 verified three-to-five-piece Syzygy WDL files from the Docker image and reported three tablebase hits on the promotion probe.

Fastchess alpha 1.8.3 ran one thread per engine, six games concurrently and reversed colors for each opening. Four smoke pairs at 2+0.02 scored 4 wins, 3 losses and 1 draw. The separate 5+0.05 screen used development opening lines 101–132, shuffled with seed 126. All 64 games ended normally. The candidate scored **28 wins, 20 losses, 16 draws** (56.25%). Pair counts from 0 to 2 points were `[2, 5, 13, 7, 5]`. Resampling opening pairs 20,000 times gave a 95% score interval of 46.9–65.6%. That includes 50%. The holdout openings remain unused. A larger equal-time match is needed before changing the default.

## Integrated engine match

The frozen single-output network scored **51.87%** against classical over 3,000 games. The sequential test reached the game limit without crossing either decision boundary. The result is inconclusive under the predeclared rule, so we kept the 500 holdout openings for a candidate that passes this screen.

Use the runner from `d39314c` or later with the verified Syzygy files, Fathom and Fastchess alpha 1.8.3. Set `model` to the seed-126 export above and `fastchess` to the executable. Both engines used one thread and 16 MB of hash. The time control was 5+0.05, with five concurrent games.

```sh
"$py" bin/experiment.py run analysis/g3/stc \
    --base 98a3880 --candidate dc78701 --candidate-net "$model" \
    --fastchess "$fastchess" --jobs 5 --repeats 6 --seed 126 --depth 7 \
    --preset stc --pairs 1500 --sprt gain
```

The audit verified the binaries, weights, opening book and evaluator fingerprints, checked move legality and game results, and found 1,500 complete color-reversed pairs. All games ended normally. The prototype screen above used a subset of the same openings, so we kept its results separate.

| Measure | Result for NNUE |
| --- | --- |
| Wins / losses / draws | 1,257 / 1,145 / 598 |
| Pair counts at 0 / ½ / 1 / 1½ / 2 points | 236 / 213 / 523 / 259 / 269 |
| Fastchess Elo estimate | +12.98 ± 11.33 |
| Normalized Elo estimate | +14.26 ± 12.43 |
| Final log likelihood ratio | +1.46, boundaries ±2.94 |

The sequential probability ratio test compared 0 with +5 normalized Elo at 5% error rates. A separate descriptive 95% interval for score was 50.23–53.50%, resampling the 1,500 opening pairs 100,000 times with seed 126. This fixed-sample interval does not account for sequential stopping. The match decision uses the likelihood ratio.
