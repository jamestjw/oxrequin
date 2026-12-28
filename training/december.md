# December NNUE

The [bundled network](../networks/oxrequin.nnue) uses the same 128 hidden
units, SCReLU activation and 27 interpolated outputs as [October](interpolation.md).
The file is still 210,824 bytes. December refers to the last Lichess
archive in the training data. Each run trained from scratch for 60 epochs.

## Training and validation

Starting with October's combined data, we added quiet positions from
the [November](https://database.lichess.org/standard/lichess_db_standard_rated_2014-11.pgn.zst)
and [December](https://database.lichess.org/standard/lichess_db_standard_rated_2014-12.pgn.zst)
2014 rated standard archives. We used Stockfish 19 at 5,000 nodes per
position, the balanced sampler and seed 126. We excluded earlier games,
normalized placements and their file reflections, including opening and
tactical fixtures. Each game belongs to one split.

| Archive | Added training rows | Total training rows | New validation rows | New test rows |
| --- | ---: | ---: | ---: | ---: |
| November | 1,313,728 | 3,009,026 | 118,628 | 117,644 |
| December | 2,117,636 | 5,126,662 | 191,723 | 190,641 |

Only the training rows were appended. Both runs kept the original
76,825 checkpoint validation positions. More rows also mean more optimizer
steps per epoch. December's best checkpoint was epoch 60. File reflection
was available for 4,117,244 positions. The exported accumulator scale was
512, with a conservative bound of 22,429 against the 32,767 limit.
The engine and Python agreed exactly on the first 10,000 positions of
each December evaluation split for both models.

Loss is the mean squared difference after applying `sigmoid(cp / 200)` to
the network and teacher scores. The intervals resample whole games 5,000
times with seed 126. They cover the difference between models on the
same positions. The 6–12 piece group is exploratory.

| Split | November | December | 95% interval for December minus November |
| --- | ---: | ---: | ---: |
| Validation | 0.010938 | 0.010254 | [−0.000765, −0.000605] |
| Test | 0.010942 | 0.010278 | [−0.000742, −0.000584] |
| Test, 6–12 pieces | 0.008458 | 0.007784 | [−0.000926, −0.000434] |

## Playing strength

Both players used identical `v0.1.27` executables, one thread, 24 MB hash
and all 145 bundled Syzygy WDL files. We reversed colors on each opening
and counted only complete pairs. Each match passed a 0/+5 normalized Elo
SPRT with 5% error rates. The descriptive 95% intervals resample opening
pairs 5,000 times with seed 126. Early stopping can inflate the estimates.

| Candidate vs control | Clock | Wins | Losses | Draws | Conventional Elo (95%) |
| --- | --- | ---: | ---: | ---: | ---: |
| November vs October | 5+0.05 | 331 | 161 | 320 | +73.83 [+55.67, +92.86] |
| November vs October | 30+0.3 | 270 | 117 | 347 | +73.50 [+56.34, +91.52] |
| December vs November | 5+0.05 | 521 | 347 | 486 | +44.90 [+30.10, +59.86] |
| December vs November | 30+0.3 | 287 | 143 | 484 | +55.20 [+40.48, +70.52] |

The comparisons have different opponents. Adding their estimates would
not give a measured gain over October. Search has also changed since
`v0.1.27`.

December's confirmation used 457 pairs from 500 fresh openings sampled
from [Stockfish's CC0 book](https://github.com/official-stockfish/books/blob/37751b08db745aa02babfa74056dd1168b9da803/8moves_v3.pgn.zip)
with seed 136. Each ECO family supplied 100 positions. We checked pawn
structures and piece placements through two plies against the original
2,000 openings. The replay verified all 914 completed games. Three
unfinished games contributed no points.

December solved all 14 tactical fixtures at depth seven. In the threefold
game, White found the draw at depth seven, four plies earlier than November.
Black needed depth eight for `19...Ba6+`, two plies later. With only
250 ms left and no increment December missed Black's draw in all ten
trials. Both networks found the drawing line from both sides in all ten
trials at each of 500+50, 2,000+50, 5,000+50 and 30,000+300 ms.

## SHA-256

| Artifact | Digest |
| --- | --- |
| October network | `94f515a5f3afe8667322838e525b76772c8e170208a62e853db90a3a1036a8ac` |
| November network | `fcc078b9b596bd25abbce3f1499265ec077a8161c152239a470f965a8d4ffc04` |
| December network | `7fdd6a4285b5ac8ad835c240f604170c104bd4ba6a25290d12cb6d66416efee8` |
| December sample | `33105f6a7274aafbde16c06b7d2420cffedc54e3adb394bdf9630003de05a0d0` |
| Combined file | `bad5d9cef96e9f52a8129456ba06ccc9973ec68334bc4e3f9770f291a8cd619a` |
| Confirmation book | `7ff820dd2de954a8331319fb4b7e98a90043bc4c6b19810919cbd246d1929aca` |
