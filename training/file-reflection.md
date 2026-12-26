# File reflection and training duration

The reflected 60-epoch model reduced prediction loss by **4.4%** on 50,000 new positions compared with the 30-epoch model trained without reflection. It requires no extra work in search. A separate blend of the previous network and classical evaluation reduced loss by 1.7% and cost more CPU time.

The [larger eight-output model](phase-experiment.md) uses piece-square features. Reflecting a position across the center files swaps a and h, b and g, c and f, and d and e. It preserves the side to move and the material on the board. Castling breaks this symmetry, so the trainer only reflects a position when neither side retains castling rights. The reflected position inherits the original Stockfish target. A finite search on the reflected board could return a different score.

The trainer makes an independent 50% choice for each eligible position each epoch. It flips the files in both perspectives with the same mask. Each original row still contributes one example per epoch. The mask has a separate random generator, keeping the shuffle sequence and number of optimizer steps unchanged at a given seed and duration. The export format, number of weights and engine evaluation path are unchanged.

## Reproduce the comparison

Use the combined training file and original checkpoint validation games from the phase comparison. The trainer blocks reflections into validation and test placements in its input, the match opening book and the tactical fixtures. `--protect` adds all placements in another JSONL file, normalized to the side to move. Supply the earlier samples too: the combined file omits the original test games and the additional validation and test games. This experiment also blocks reflections into any previously sampled training placement.

```sh
gpu=analysis/g2/cuda/bin/python
py=analysis/nnue/env/bin/python
base=analysis/g3
out=analysis/g4
mkdir -p "$out"
for seed in 126 127 128; do
    "$gpu" training/train.py "$base/larger.jsonl" "$out/plain-60-$seed" \
        --device cuda --screlu --phase-buckets --seed "$seed" --epochs 60
    for epochs in 30 60; do
        "$gpu" training/train.py "$base/larger.jsonl" "$out/mirror-$epochs-$seed" \
            --device cuda --screlu --phase-buckets --seed "$seed" --epochs "$epochs" \
            --mirror-files --protect "$base/excluded.jsonl" --protect "$base/extra.jsonl"
        "$py" training/report.py "$base/extra.jsonl" "$out/mirror-$epochs-$seed/model.nnue" \
            --reference "$base/larger-phase-$seed/model.nnue" --validation-only
    done
done
```

Reuse `larger-phase-*` as the 30-epoch controls. Both durations start from scratch, with the cosine schedule spanning the requested number of epochs. Each run uses its best checkpoint on the original validation split. Of 1,271,265 training positions, 1,022,352 were eligible for reflection.

## Selection

Select the lowest integer loss on the 37,800 additional validation positions at seed 126. Seeds 127 and 128 check robustness. The selected export stays fixed through those repeats. As before, loss measures squared error against Stockfish after applying `sigmoid(cp / 200)`.

| Schedule, seed 126 | Checkpoint | All positions | 6–12 pieces | Paired 95% interval vs 30 epochs without reflection, all positions |
| --- | ---: | ---: | ---: | ---: |
| 30 epochs | 30 | 0.013110 | 0.011213 | Reference |
| 60 epochs | 18 | 0.013535 | 0.011539 | [+0.000323, +0.000532] |
| 30 epochs with reflection | 29 | 0.012729 | 0.010529 | [−0.000619, −0.000142] |
| 60 epochs with reflection | 59 | **0.012528** | **0.010187** | [−0.000832, −0.000329] |

Without reflection, doubling the schedule increased validation loss. With reflection, extending the schedule reduced overall loss by 0.000201 [−0.000345, −0.000056]. For 6–12 pieces the corresponding interval included zero [−0.000778, +0.000114].

The frozen seed-126 network uses scale 1,024 with a conservative bound of 24,983. Its SHA-256 is `281303d9e4b59a811fd39d751df441c0661cf370ce6cb6c54b91d3e9c8e35c6b`. Each of the nine new exports matched the engine on 10,000 positions covering every piece count from 6 through 32.

| Validation loss | 30 epochs | 60 epochs | Reflected, 30 epochs | Reflected, 60 epochs |
| --- | ---: | ---: | ---: | ---: |
| Seed 127 | 0.013078 | 0.013514 | 0.012545 | 0.012511 |
| Seed 128 | 0.013244 | 0.013960 | 0.012744 | 0.012555 |
| Median across all three seeds | 0.013110 | 0.013535 | 0.012729 | 0.012528 |
| Median on 6–12 pieces | 0.011091 | 0.011539 | 0.010047 | 0.009874 |

Reflection reduced loss at both durations for all three seeds. Each paired 95% interval for reflection versus its equal-duration control excluded zero. With reflection, the extra 30 epochs helped less consistently: the paired interval included zero for seed 127. These runs share the same validation games.

## Separate hybrid comparison

Using the previous 30-epoch network, we tuned a blend on the original validation games. First fit a multiplier for NNUE scores in steps of 0.05 from 0.80 to 1.20, then the classical fraction in steps of 0.05 from 0 to 0.50. The fixed formula in side-to-move centipawns was `0.85 × 0.95 × NNUE + 0.15 × 1.575 × classical`.

On the additional validation games the blend scored 0.012817, compared with 0.013110 for pure NNUE and 0.013093 for the NNUE multiplier alone. Switching entirely to calibrated classical on 6–12 pieces increased overall loss to 0.013462.

An isolated engine build matched the blend rounded to internal score units on all 37,800 positions. In 12 interleaved runs of the 22-case search benchmark, the blend processed 632,348 nodes/s versus 708,480 for pure NNUE. The blend also searched more nodes (266,649 vs 249,491). Background CPU load made timings noisy. This prototype remains outside the engine. Prediction loss and benchmark speed cannot establish a playing-strength gain.

Applying the same tuning procedure to the reflected 60-epoch network selected the same coefficients. Validation loss fell from 0.012528 to 0.012334. This was exploratory; the two frozen comparisons are pure reflected NNUE versus the previous network, and the previous network's blend versus that same previous network.

## Independent confirmation

Reserve the entire next sample from the same September 2014 archive. Use the unbalanced sampler with seed 126, four workers, Stockfish 19 and 5,000 nodes per position. Ignore the sampler's split field for this run: all 50,000 positions are held out. Exclude every game, normalized placement and file reflection from the earlier samples, plus the openings and tactics and their reflections. Apply this exclusion even to earlier boards with castling rights. The audit checked the game IDs, unique inputs, quiet teacher moves and classical scores for all 19,835 contributing games. The sample SHA-256 is `ec52157b62ee25e2f31d189cb7c4312552d7e71d90f18324c7a82c04bd714a0d`.

| Pieces | Positions | Previous network | Reflected, 60 epochs | Previous network blended with classical |
| --- | ---: | ---: | ---: | ---: |
| All | 50,000 | 0.014655 | **0.014006** | 0.014409 |
| 6–12 | 2,591 | 0.015414 | 0.014575 | 0.014717 |
| 13–24 | 25,639 | 0.014836 | 0.013950 | 0.014393 |
| 25–32 | 21,770 | 0.014352 | 0.014005 | 0.014391 |

We resampled whole games 10,000 times with seed 126. To account for two primary comparisons, each overall difference uses a 97.5% interval. Relative to the previous network, the reflected model's loss difference was −0.000649 [−0.000926, −0.000373], and the blend's was −0.000246 [−0.000339, −0.000155].

The reflected model's endgame result remains uncertain: the exploratory 95% interval was [−0.001916, +0.000229] over 1,676 games. The blend improved endgame prediction [−0.000943, −0.000455] but showed no clear gain on 25–32 pieces. This sample has fewer endgames proportionally than the earlier validation set. Compare candidates within a sample.

## Search checks

The engine at `efc97e4` loaded the reflected network with BLAKE2b-256 fingerprint `7109735cfbd1ee0e1b99272a677a52eb39b298071773cb7d5e2e9cead7e5b00a`. Switching to the previous network and back reproduced the depth-six start position score and node count. All 145 bundled Syzygy checksums matched and an eligible promotion search reported three tablebase hits.

Against classical `98a3880`, both builds passed the tests and depth-four perft and solved all 14 tactical positions at depth seven. A 2+0.02 smoke match returned seven wins, one draw and no losses for the reflected network. We verified the engine names and network fingerprint in the PGN, legal moves, normal game completions and four reversed-color opening pairs. Four pairs are too few for a strength decision.

## Short-time-control match

The [eight-output network](architecture.md) passed the 5+0.05 screen against classical. Fastchess stopped after 325 complete opening pairs when the log likelihood ratio reached +2.95, above the +2.94 threshold. The test compared 0 against +5 normalized Elo with 5% error rates. We verified normal terminations, move legality, colors, starting positions and evaluator fingerprints for all 650 games.

| Measure | Result for NNUE |
| --- | --- |
| Wins / losses / draws | 369 / 159 / 122 |
| Score | 430 / 650 (66.15%) |
| Pair counts at 0 / ½ / 1 / 1½ / 2 points | 26 / 28 / 92 / 68 / 111 |
| Fastchess Elo estimate | +116.42 ± 26.44 |
| Normalized Elo estimate | +126.93 ± 26.71 |

The estimate comes from a sequentially stopped match on development openings. It applies to this configuration. The comparison tests the full candidate against classical; it cannot isolate the contribution of reflection, output count or sample size.

```sh
"$py" bin/experiment.py run analysis/g4/stc \
    --base 98a3880 --candidate efc97e4 --candidate-net "$out/mirror-60-126/model.nnue" \
    --fastchess "$fastchess" --jobs 5 --repeats 6 --seed 126 --depth 7 \
    --preset stc --pairs 1500 --sprt gain
```

## Long-time-control confirmation

The same frozen September network **passed the 30+0.3 confirmation** against classical on reserved openings. Fastchess accepted the gain after 246 complete pairs out of a possible 500. The log likelihood ratio and upper boundary both display as +2.94 after rounding. The tournament log explicitly accepted H1 and the runner recorded `sprt_h1`.

| Measure | Result for NNUE |
| --- | --- |
| Wins / losses / draws | 300 / 93 / 99 |
| Score | 349.5 / 492 (71.04%) |
| Pair counts at 0 / ½ / 1 / 1½ / 2 points | 8 / 21 / 63 / 64 / 90 |
| Fastchess Elo estimate | +155.85 ± 29.37 |
| Normalized Elo estimate | +186.33 ± 30.70 |

The 500 reserved openings were disjoint from all 1,500 development openings. We verified the same engine revisions, network SHA-256 and Fastchess binary as in the short match. The audit verified both colors for each completed opening, normal terminations, legal moves, engine identities and agreement between the PGN and the tournament totals. The two estimates describe separate time controls. The classical default and live bot configuration remain unchanged pending review.

```sh
"$py" bin/experiment.py run analysis/g4/ltc \
    --base 98a3880 --candidate efc97e4 --candidate-net "$out/mirror-60-126/model.nnue" \
    --fastchess "$fastchess" --jobs 5 --repeats 6 --seed 126 --depth 7 \
    --preset ltc --holdout --pairs 500 --sprt gain
```
