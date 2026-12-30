# December NNUE results

The [December network](../networks/oxrequin.nnue) replaces [October](interpolation.md)
in the Docker image. Both use 128 hidden units, SCReLU activation, and
27 interpolated outputs. Each file takes 210,824 bytes. The bundled file also
[subtracts 40 centipawns](#lowering-the-score-by-40-centipawns) from every score.
The results before that section use December without the offset.

## Match results

December scored **64.10%** against October in 592 games at `5+0.05`.
The estimated gain was **+100.74 Elo** on `ea2ac0d`. This build predates
the changes to capture ordering in #44 and bishop and knight endings in
#46. The four matches involving November used `v0.1.27`.

| Candidate vs control | Clock | Wins | Losses | Draws | Conventional Elo (95%) |
| --- | --- | ---: | ---: | ---: | ---: |
| December vs October | 5+0.05 | 255 | 88 | 249 | +100.74 [+80.65, +122.18] |
| November vs October | 5+0.05 | 331 | 161 | 320 | +73.83 [+55.67, +92.86] |
| November vs October | 30+0.3 | 270 | 117 | 347 | +73.50 [+56.34, +91.52] |
| December vs November | 5+0.05 | 521 | 347 | 486 | +44.90 [+30.10, +59.86] |
| December vs November | 30+0.3 | 287 | 143 | 484 | +55.20 [+40.48, +70.52] |

Both sides ran identical executables with one thread, a 24 MB hash table,
and all 145 bundled Syzygy files. We played each opening twice with
colors reversed. Only complete pairs counted.

All five matches passed a sequential probability ratio test for a gain
of 5 normalized Elo against a baseline of zero. We set both error rates
to 5%. The table reports conventional Elo. We estimated the 95% intervals
by resampling opening pairs 5,000 times with seed 126. Stopping early
can inflate the estimates.

For December against October we shuffled the first 1,500
[development openings](../bin/balanced-2000.epd) with seed 155.
The test stopped after 296 complete pairs. We replayed all 592 games
and excluded three unfinished games. Use the direct result to compare
the two networks. Adding the gains against November would mix results
from different matches.

For December against November at `30+0.3`, we sampled 500 fresh openings from
[Stockfish's opening book](https://github.com/official-stockfish/books/blob/37751b08db745aa02babfa74056dd1168b9da803/8moves_v3.pgn.zip)
with seed 136. We took 100 openings from each ECO group, A through E.
No opening shared a pawn structure with the original 2,000 openings.
We also checked for shared piece placements through two plies.
We replayed all 914 games in the 457 completed pairs and excluded three
unfinished games.

## Threefold repetition under time pressure

December solved all 14 [tactical tests](../test/fixtures/tactics.epd)
at depth seven. November needed depth eleven to find White's draw
in the `threefold` test.

We also tested Black's reply after `19.Kb5`. December found `19...Ba6+`
at depth eight. November found it at depth six. With 250 ms left and
no increment, December missed Black's draw in all ten trials.

Both networks found the draw in all ten trials per side at four longer
time controls. In milliseconds, the time left plus the increment per
move was `500+50`, `2000+50`, `5000+50`, or `30000+300`.

## Training data

Each network takes its name from the latest Lichess archive in its
training data. We added quiet positions from the
[November 2014 archive](https://database.lichess.org/standard/lichess_db_standard_rated_2014-11.pgn.zst)
to October's training set. We then added positions from the
[December 2014 archive](https://database.lichess.org/standard/lichess_db_standard_rated_2014-12.pgn.zst)
to November's training set.

| Archive | Added training positions | Total training positions | New validation positions | New test positions |
| --- | ---: | ---: | ---: | ---: |
| November | 1,313,728 | 3,009,026 | 118,628 | 117,644 |
| December | 2,117,636 | 5,126,662 | 191,723 | 190,641 |

We used the [balanced sampler](generation-two.md) with seed 126.
Stockfish 19 scored each position at 5,000 nodes. We excluded games
from earlier samples. We also excluded normalized piece placements
and their file reflections from earlier samples, openings, and tactical tests.
All positions from a game stayed in the same split.

We trained each network from scratch for 60 epochs. The larger training
set gave the optimizer more steps per epoch. Both runs used the same
76,825 positions to select a checkpoint. December's lowest loss came at
epoch 60. We could reflect 4,117,244 training positions across the files.

December uses an [accumulator scale](binary-format.md#header) of 512.
The upper bound on the absolute sum is 22,429, below the signed 16-bit
limit of 32,767. We checked the first 10,000 positions in each of
December's validation and test sets. The engine and Python gave identical
scores for both networks.

## Prediction loss

December reduced test loss by 6.06% against November on 190,641 positions.
We applied `sigmoid(cp / 200)` to the network score and the Stockfish
score, then measured the mean squared difference.

| Split | November | December | 95% interval for December minus November |
| --- | ---: | ---: | ---: |
| Validation | 0.010938 | 0.010254 | [−0.000765, −0.000605] |
| Test | 0.010942 | 0.010278 | [−0.000742, −0.000584] |
| Test, 6 to 12 pieces | 0.008458 | 0.007784 | [−0.000926, −0.000434] |

We compared both networks on the same positions and resampled whole
games 5,000 times with seed 126. The last row is an exploratory result.

## Testing 256 hidden units

In the [earlier width test](generation-two.md#full-validation-results),
256 units increased validation loss at all three seeds. We repeated the
comparison with December's 5,126,662 training positions, file reflection
and interpolated outputs. We changed only the width. All four fits
selected epoch 60. The 128-unit control at seed 126 reproduced the
released network byte for byte.

| Split | Seed | Loss at 128 | Loss at 256 | Reduction | Paired 95% interval for 256 minus 128 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Validation | 126 | 0.01025414 | 0.00968217 | 5.58% | [−0.0006494, −0.0004934] |
| Validation | 127 | 0.01027887 | 0.00970637 | 5.57% | [−0.0006507, −0.0004952] |
| Test | 126 | 0.01027836 | 0.00970818 | 5.55% | [−0.0006483, −0.0004916] |

After both validation runs passed, we compared the seed-126 networks
on the same 190,641 December test positions used above. Loss fell by
2.95% with 6–12 pieces, 4.37% with 13–24 and 7.55% with 25–32.
The engine and Python agreed on the first 10,000 scores for each
network on each split we evaluated.

Both widths solved all 14 tactics by depth seven on `v0.1.27`.
Both scored White's repetition as a draw at depth seven. Black's score
reached zero at depth six with 256 units and depth eight with 128.
The image still uses 128 units. We need timed games to learn whether
the better predictions offset the cost of evaluating a wider network.

## Lowering the score by 40 centipawns

December scores the side to move too high in the bots' own games. We scored
3,058 quiet positions from those games twice, once with each side to move, and
averaged the two scores. The average is the bonus for having the move. It was
61 cp for December and 18 cp for Stockfish 18.

We subtracted 40 cp from every output bias and left the other weights alone:

```sh
python training/offset.py december.nnue networks/oxrequin.nnue -40
```

Against December without the offset, on the same executable at `10+0.1`:

| Engine | Wins | Losses | Draws | Ptnml(0-2) | Elo (95%) |
| --- | ---: | ---: | ---: | --- | ---: |
| `v0.1.35` | 155 | 117 | 528 | [7, 80, 194, 106, 13] | +16.5 [+2.7, +30.4] |
| `v0.1.33` | 156 | 114 | 530 | [9, 69, 208, 99, 15] | +18.3 [+4.5, +32.0] |

The [experiment log](../EXPERIMENTS.md#lowering-the-network-score) describes the
rule for each match. We tried only 40 cp, so another offset may be better.
Measure the offset again for every new network.

The offset does not fix the larger error. In the bots' own games the network also
favors the bot by about 60 cp. On human games, which the test set uses, the mean
error is 7 cp, so the test loss does not show the problem.

## SHA-256 checksums

| Artifact | Digest |
| --- | --- |
| October network | `94f515a5f3afe8667322838e525b76772c8e170208a62e853db90a3a1036a8ac` |
| November network | `fcc078b9b596bd25abbce3f1499265ec077a8161c152239a470f965a8d4ffc04` |
| December network | `7fdd6a4285b5ac8ad835c240f604170c104bd4ba6a25290d12cb6d66416efee8` |
| December minus 40 cp, bundled | `9450ce55af718bec96d6eca6569716cd86c1f7e6c0edc3ee412edce9a852489d` |
| December, 256 units, seed 126 | `7c91fa972428c60c5509a41614e6828d4da169cb758708a0da3f6e40361585f9` |
| December sample | `33105f6a7274aafbde16c06b7d2420cffedc54e3adb394bdf9630003de05a0d0` |
| Combined file | `bad5d9cef96e9f52a8129456ba06ccc9973ec68334bc4e3f9770f291a8cd619a` |
| Confirmation book | `7ff820dd2de954a8331319fb4b7e98a90043bc4c6b19810919cbd246d1929aca` |
