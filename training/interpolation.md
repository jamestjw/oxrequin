# Interpolating the eight phase outputs

The [September network](architecture.md) switches between eight outputs at fixed piece counts. With ten pieces it uses the second output; after a capture down to nine it uses the first. We tested whether gradually changing the output weights reduces prediction error. On 38,025 new October positions this reduced loss by **0.64%** for the same network. Training on more data and applying interpolation reduced loss by **5.18%** against the same baseline. The larger interpolated model also [won a direct match](#head-to-head-match).

The bundled [networks/oxrequin.nnue](../networks/oxrequin.nnue) is the larger interpolated 60-epoch model from this experiment. The Docker build verifies its SHA-256 against the value below.

## Convert an existing network

```sh
py=analysis/nnue/env/bin/python
"$py" training/interpolate.py analysis/g4/mirror-60-126/model.nnue analysis/g4/interpolated.nnue
```

The converter requires an eight-output `OXNNUE03` source and a new destination. The `OXNNUE04` file keeps the same header fields, hidden weights, bias and scale. It stores 27 pairs of signed 16-bit output rows, followed by 27 signed 32-bit biases. At width 128 the file grows from 201,020 to 210,824 bytes.

Each original output sits at the midpoint of its range: 7.5, 11, 14.5, 18, 21, 24.5, 28 and 31 pieces. For each integer count from 6 through 32 we linearly interpolate the two nearest bracketing outputs, rounding each quantized coefficient and bias to the nearest integer. Outside the midpoints we use the nearest endpoint. For example, at 19 pieces we take two thirds of the 18-piece output and one third of the 21-piece output.

The engine selects row pair `max(0, pieces - 6)` and evaluates it once. All interpolation happens during conversion. Earlier files keep their original scoring behavior.

## Experiment

On the original validation games we compared interpolation strengths 0%, 25%, 50%, 75% and 100%, where 0% retains the old output at each count. Full interpolation won at seeds 126–128 for both the original phase experiment and the reflected 60-epoch model. We then fixed full interpolation for October.

We sampled 500,000 additional quiet positions from the October 2014 Lichess rated standard archive, using the [balanced sampler](generation-two.md) with seed 126, six workers and Stockfish 19 at 5,000 nodes. We excluded prior game IDs, normalized positions and their file reflections, including the 50,000-position confirmation set, plus the opening and tactical fixtures and their reflections. The audit verified game separation, input uniqueness, quiet teacher moves and classical scores. Two searches hit depth 245 before the node budget.

| October split | Games | Positions | 6–12 pieces |
| --- | ---: | ---: | ---: |
| Training | 102,259 | 424,033 | 118,792 |
| Validation | 12,437 | 37,942 | 3,936 |
| Test | 12,484 | 38,025 | 4,013 |

Append the October training rows to the [previous combined file](phase-experiment.md), retaining its original checkpoint validation split. The resulting training set contains 1,695,298 positions. Repeat the [reflection procedure](file-reflection.md) with seed 126 for 30 and 60 epochs, adding `--protect` for the reserved sample and October data. Of these positions, 1,361,909 were eligible for reflection. Equal epochs on more rows also increase the number of optimizer steps.

```sh
out=analysis/g5
for epochs in 30 60; do
    model="$out/mirror-$epochs-126"
    analysis/g2/cuda/bin/python training/train.py "$out/combined.jsonl" "$model" \
        --device cuda --screlu --phase-buckets --epochs "$epochs" --seed 126 --mirror-files \
        --protect analysis/g3/excluded.jsonl --protect analysis/g3/extra.jsonl \
        --protect analysis/g4/reserved.jsonl --protect "$out/october.jsonl"
    "$py" training/interpolate.py "$model/model.nnue" "$out/larger$epochs.nnue"
done
```

| Model | October validation, eight outputs | October validation, interpolated |
| --- | ---: | ---: |
| Previous reflected model, 60 epochs | 0.011706 | 0.011647 |
| Larger sample, 30 epochs | 0.011329 | 0.011298 |
| Larger sample, 60 epochs | 0.011301 | **0.011259** |

We selected the larger candidate with the lowest October validation loss. Its best checkpoint was epoch 57, with scale 1,024 and an accumulator bound of 29,497. We then tested two predeclared comparisons against the previous eight-output model. Loss is mean squared error against Stockfish after applying `sigmoid(cp / 200)`.

| October test | Previous | Previous interpolated | Larger interpolated |
| --- | ---: | ---: | ---: |
| All | 0.012474 | 0.012394 | 0.011828 |
| 6–12 pieces | 0.009609 | 0.009567 | 0.009524 |
| 13–24 pieces | 0.012650 | 0.012552 | 0.011959 |
| 25–32 pieces | 0.013029 | 0.012962 | 0.012289 |

Resampling whole games 10,000 times with seed 126 gave paired 97.5% intervals of [−0.000122, −0.000038] for interpolation alone and [−0.000888, −0.000412] for the larger interpolated candidate. The intervals account for two overall comparisons. Neither comparison established a gain on 6–12 pieces. These results measure prediction error; a separate match is needed to measure playing strength.

For all three conversions, engine and Python scores matched exactly on every October validation position. Both classical and the previous eight-output network reproduced all 22 benchmark cases, including node counts, against the earlier build.

| Artifact | SHA-256 |
| --- | --- |
| October rated standard archive | `093366fd90fe6c2c75a76e80d7a52c9fcf98101a9be1ae2241cf1a7ee87dcb3b` |
| October sample | `7406375ff531ea4de590fa2e2dd882624f45773dfb33b643e226f945cfbb6f91` |
| Combined file | `d9d55391ffbe586897e1f8e85726c18ef30cf838ff9dd7ad190f4bd6f8fa97df` |
| Previous network after interpolation | `e189d047c7732ad403c8596ba2bebe6740170e33ed0b8ab24d333f99ac40d065` |
| Larger network before interpolation | `607f375255c33e0058dea5f83d0c48baa99cab7c45eb9eb8612b2ba42b0dccff` |
| Larger network after interpolation | `94f515a5f3afe8667322838e525b76772c8e170208a62e853db90a3a1036a8ac` |

## Head-to-head match

The October model scored **57.70%** against September at 5+0.05. Both sides used identical copies of the release binary built at `260de38` with Fathom and the 145 verified Syzygy files. Each started with `--eval-file` pointing to its frozen weights. The September control was the original eight-output model from the [classical comparison](file-reflection.md#short-time-control-match).

Fastchess alpha 1.8.3 ran three games concurrently, one thread per engine, 16 MB hash, with seed 126 and reversed colors on the development openings. The SPRT tested 0 against +5 normalized Elo at 5% error rates. It accepted the gain after 588 complete pairs, before the 1,500-pair cap.

| Measure | October vs September |
| --- | --- |
| Wins / losses / draws | 487 / 306 / 383 |
| Score | 678.5 / 1,176 |
| Pair counts at 0 / ½ / 1 / 1½ / 2 points | 41 / 102 / 192 / 141 / 112 |
| Fastchess Elo estimate | +53.90 ± 16.78 |
| Normalized Elo estimate | +64.86 ± 19.86 |
| Final log likelihood ratio | +2.95, boundaries ±2.94 |

The audit verified the binary hashes, both network identities in each PGN, move legality, normal game completions and reversed colors. The match measures the combined change in training and output selection. It cannot attribute the gain to interpolation alone, and the Elo estimate applies to this opponent and time control.

## Direct comparison with classical

The frozen October network also passed the 5+0.05 test directly against classical `98a3880`. The candidate used `260de38` and the same weights as in the head-to-head match. Its BLAKE2b-256 fingerprint was `0f0f3b0402a15d664328dc1c964cb1bac00e7eea26c9721b7e1998af4d2aa15a`. Both engines solved all 14 tactics at depth seven. The runner passed the tests and depth-four perft.

| Measure | October vs classical at 5+0.05 |
| --- | --- |
| Wins / losses / draws | 315 / 97 / 88 |
| Score | 359 / 500 (71.80%) |
| Pair counts at 0 / ½ / 1 / 1½ / 2 points | 13 / 15 / 64 / 57 / 101 |
| Fastchess Elo estimate | +162.35 ± 31.04 |
| Normalized Elo estimate | +184.27 ± 30.45 |
| Final log likelihood ratio | +2.95, boundaries ±2.94 |

Fastchess accepted the gain after 250 complete pairs. The audit verified both colors, starting positions, legal moves, fingerprints and normal terminations. The Elo estimates are specific to the opponent and time control. Keep the matches separate when interpreting the results.

```sh
"$py" bin/experiment.py run analysis/g5/classical-stc \
    --base 98a3880 --candidate 260de38 --candidate-net analysis/g5/larger60.nnue \
    --fastchess "$fastchess" --jobs 3 --repeats 6 --seed 126 --depth 7 \
    --preset stc --pairs 1500 --sprt gain
```

## Long-time-control confirmation

The bundled October network scored **76.44% against classical at 30+0.3**. Fastchess accepted the gain after 208 complete opening pairs out of a possible 500. The SPRT tested 0 against +5 normalized Elo with 5% error rates. The network, engine revisions (`260de38` and `98a3880`) and Fastchess executable matched the short test. These results apply to those search revisions.

| Measure | October vs classical at 30+0.3 |
| --- | --- |
| Wins / losses / draws | 273 / 53 / 90 |
| Score | 318 / 416 (76.44%) |
| Pair counts at 0 / ½ / 1 / 1½ / 2 points | 3 / 11 / 48 / 55 / 91 |
| Fastchess Elo estimate | +204.48 ± 33.06 |
| Normalized Elo estimate | +259.03 ± 33.39 |
| Final log likelihood ratio | +2.95, boundaries ±2.94 |

Five games ran concurrently. Game 417 finished before game 416, and Fastchess stopped games 418–421 when the test ended. The PGN therefore contains one extra October win whose reverse-color game never finished. We checked all 417 finished games against the event log for legal moves, engine identities, openings and normal terminations. Counting only complete pairs reproduced Fastchess's totals exactly.

The 500 reserved openings were disjoint from the 1,500 development openings. The [September confirmation](file-reflection.md#long-time-control-confirmation) used the same reserved book. The two tests can share openings and should be interpreted separately.

```sh
"$py" bin/experiment.py run analysis/g5/classical-ltc \
    --base 98a3880 --candidate 260de38 --candidate-net networks/oxrequin.nnue \
    --fastchess "$fastchess" --jobs 5 --repeats 6 --seed 126 --depth 7 \
    --preset ltc --holdout --pairs 500 --sprt gain
```
