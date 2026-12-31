# Experiment log

Use this log to check whether a change has already been tested.
See [how to run a match](SEARCH_PERF.md#fastchess-matches) for the test procedure.

| Topic | Results |
| --- | --- |
| Playing strength | [Gains](#changes-that-worked) and [search changes with no clear gain](#search-changes-that-showed-no-gain) |
| Networks | [Test80](training/test80.md), [earlier networks](#networks-before-test80), and [training changes](#training-changes-that-showed-no-gain) |
| Speed | [Speedups](#speed-changes-that-worked) and [unsuccessful changes](#speed-changes-that-showed-no-gain) |
| Endgames | [Bishop and knight](#bishop-and-knight-against-a-lone-king) and [distance tables](#distance-tables-for-won-endings) |

## Use this log

Before you start an experiment, search this page and open pull requests for the idea. Repeat an old
experiment only if something relevant has changed, such as the network, a margin,
or a related search rule. Say what changed in the new entry.

After an experiment ends, add a row to the matching table, even if the idea failed.
Record these facts:

- the change, with its margins and limits
- the date
- the opponent, the time control, and the network, if they differ from the text above
  the table
- the number of games, the Elo with its 95% range, and the pentanomial counts
- the likely reason for the result, and when to retry the idea

If you have no evidence for a reason, write "Not known". Start a guess with "We think".

## Read the results

`Ptnml(0-2)` counts [opening pairs](SEARCH_PERF.md#score-opening-pairs) by the
candidate's total points in both games, in order from 0 to 2 in half-point steps.

If the Elo range includes 0, the match did not show a difference. The idea can still
have a small effect. An 800-game match can miss a gain of about 15 Elo.

A match that stops early because the SPRT accepted the change usually overstates
the gain.

## Changes that worked

Each match used one thread unless the row says otherwise.
The Docker image switched directly from October to December. We tested
December against October on `ea2ac0d`
and used `v0.1.27` for the matches involving November.

| Date | Change | Time control | Games | Elo (95%) | Ptnml(0-2) | PR |
| --- | --- | --- | ---: | ---: | --- | --- |
| 2026-12-21 | Prune shallow nodes with tighter margins and after captures | 5+0.05 | 396 | +80 ± 27 | [9, 26, 63, 66, 34] | #19 |
| 2026-12-21 | Keep the hash table between moves, store it in one block and spend more time per move | 10+0.1 | 342 | +98 ± 30 | [7, 21, 49, 59, 35] | #21 |
| 2026-12-23 | Score more piece and passed-pawn features | 5+0.05 | 560 | +56 ± 23 | [15, 47, 102, 65, 51] | #22 |
| 2026-12-23 | Skip moves that lose too much material near the leaves | 5+0.05 | 1046 | +29 ± 16 | [30, 98, 209, 126, 60] | #22 |
| 2026-12-23 | Spend clock time by how settled the best move is | 10+0.1 | 1370 | +22 ± 13 | [32, 154, 258, 176, 65] | #22 |
| 2026-12-26 | Reduce late quiet moves at the root and at PV nodes | 3+0.03 | 816 | +38 [+20, +57] | [19, 90, 140, 101, 58] | #28 |
| 2026-12-27 | Skip quiet moves that cannot reach alpha (futility pruning) | 10+0.1 | 358 | +77 [+52, +102] | [2, 29, 57, 71, 20] | #39 |
| 2026-12-27 | Futility pruning, with four threads | 3+0.03 | 400 | +66 [+41, +91] | [5, 34, 68, 67, 26] | #39 |
| 2026-12-28 | Search equal captures before killers and quiet moves, instead of after them | 10+0.1 | 648 | +40 [+23, +57] | [8, 54, 142, 96, 24] | #44 |
| 2026-12-28 | Search equal captures earlier, with four threads | 3+0.03 | 400 | +45 [+21, +68] | [5, 41, 70, 66, 18] | #44 |
| 2026-12-28 | December vs October on `ea2ac0d` | 5+0.05 | 592 | +101 [+81, +122] | [4, 36, 95, 111, 50] | #45 |
| 2026-12-27 | November `fcc078b9b596` vs October on `v0.1.27` | 5+0.05 | 812 | +74 [+56, +93] | [17, 56, 141, 124, 68] | None |
| 2026-12-27 | November vs October on `v0.1.27` | 30+0.3 | 734 | +74 [+56, +92] | [6, 52, 139, 123, 47] | None |
| 2026-12-28 | December `7fdd6a4285b5` vs November on `v0.1.27` | 5+0.05 | 1354 | +45 [+30, +60] | [46, 120, 224, 188, 99] | #45 |
| 2026-12-28 | December vs November on `v0.1.27`, fresh openings | 30+0.3 | 914 | +55 [+40, +71] | [9, 71, 181, 159, 37] | #45 |
| 2026-12-28 | Learn more from quiet moves, score them by the move they answer, and keep the scores between moves | 5+0.05 | 770 | +33 ± 16 | [6, 76, 174, 98, 31] | #49 |
| 2026-12-28 | The same history changes, on held-out openings | 10+0.1 | 576 | +42 ± 17 | [6, 43, 128, 97, 14] | #49 |
| 2026-12-28 | The same history changes, with four threads | 3+0.03 | 400 | +32 ± 23 | [10, 31, 83, 64, 12] | #49 |
| 2026-12-29 | Think during the opponent's turn (pondering) | 5+0.05 | 800 | +69 [+54, +85] | [4, 49, 178, 124, 45] | #53 |
| 2026-12-29 | [Tune 15 search settings together](#tuning-search-settings-together), with two more move histories, against #49 | 5+0.05 | 586 | +39 ± 16 | [6, 33, 154, 89, 11] | #51 |
| 2026-12-29 | #49 and the joint tuning together, against `c82b9c9` (`v0.1.33`) | 10+0.1 | 422 | +58 ± 20 | [2, 26, 99, 68, 16] | #51 |
| 2026-12-30 | [Test80 network](training/test80.md) trained in Python, 512 hidden units, against December, with Syzygy tablebases, held-out openings | 10+0.1 | 400 | +235 ± 32 | [1, 8, 30, 76, 85] | #55 |
| 2026-12-30 | Test80 512 trained in Python against the same recipe trained with Bullet, with Syzygy tablebases | 5+0.05 | 3,000 | +0.6 ± 7.5 | [48, 356, 686, 363, 47] | #55 |
| 2026-12-30 | [Test80 network](training/test80.md) trained with Bullet, 512 hidden units, against December on `v0.1.35`, held-out openings | 10+0.1 | 520 | +228 ± 31 | [2, 20, 37, 79, 122] | #55 |
| 2026-12-30 | Test80 512 (Bullet) against December, with four threads, held-out openings | 3+0.03 | 300 | +182 ± 32 | [1, 4, 45, 50, 50] | #55 |
| 2026-12-30 | Test80 512 (Bullet) against December, with Syzygy tablebases, held-out openings | 5+0.05 | 400 | +231 ± 29 | [0, 7, 29, 88, 76] | #55 |
| 2026-12-30 | Test80 with 256 hidden units against December, held-out openings | 10+0.1 | 800 | +180 ± 20 | [4, 22, 92, 153, 129] | #55 |
| 2026-12-30 | Test80 512 (Bullet) against Test80 256 | 5+0.05 | 984 | +51 ± 14 | [9, 86, 189, 169, 39] | #55 |
| 2026-12-30 | Test80 256 against Test80 128 | 5+0.05 | 546 | +119 ± 21 | [5, 20, 86, 114, 48] | #55 |
| 2026-12-30 | Test80 128 against December | 5+0.05 | 706 | +96 ± 23 | [19, 49, 101, 90, 94] | #55 |
| 2026-12-30 | [Subtract 40 cp from every network score](#lowering-the-network-score), on `v0.1.35` | 10+0.1 | 800 | +17 [+3, +30] | [7, 80, 194, 106, 13] | #54 |
| 2026-12-31 | [Correct the evaluation from earlier search results](#correcting-the-evaluation-from-search-results), with two threads, against `524a9c2` | 5+0.05 | 4,000 | +11 ± 6 | [42, 381, 1057, 453, 67] | #63 |
| 2026-12-31 | The same evaluation correction, with four threads | 3+0.03 | 3,000 | +7 ± 7 | [35, 307, 767, 344, 47] | #63 |
| 2026-12-31 | The same evaluation correction, with one thread | 5+0.05 | 1,000 | +21 ± 12 | [9, 91, 250, 131, 19] | #63 |
| 2026-12-30 | The same evaluation correction, with one thread, against `v0.1.36`, held-out openings | 10+0.1 | 1,000 | +14 ± 12 | [10, 93, 259, 122, 16] | #63 |

The pondering match compared the same engine with and without pondering, on `c82b9c9` with the
December network and no Syzygy tables. Fastchess cannot ponder, so a small script played the games
and sent the same commands as golichess. Each engine had its own core. The engine predicted 65% of
its opponent's replies and never lost on time. Expect a smaller gain on Lichess: with a one-second
search, the engine predicted 54% [49%, 59%] of 400 replies from real bot games, and opponents there
may ponder too.

The Test80 networks learned from games that Leela Chess Zero played against itself. December
learned from human games. The Test80 matches ran without Syzygy tablebases unless the row names
them. The bundled Test80 512 comes from our Python trainer. The network marked Bullet and the
128-unit and 256-unit networks come from Bullet, a trainer written in Rust. Test80 256 and
Test80 512 (Bullet) differ only in width. Test80 256 also trained for four times as long as
Test80 128, so their match does not measure width alone. We tuned the search settings with
December. Tune them again with Test80.

PR #37 made the search about 30% faster and kept its results the same. For the
older networks, read [Networks before Test80](#networks-before-test80).

## Correcting the evaluation from search results

The search often finds that the network's score for a position was too high or too low. The engine now
remembers these errors and corrects the score of similar positions. Two positions are similar if they
have the same side to move and the same pawns, or the same other pieces of one side. The correction is
at most one pawn. It shrinks to zero between scores of 5 and 10 pawns.

We tried this on `f370c49` with pawns only, and two matches
[did not confirm the gain](#with-an-nnue-network). This version also learns from each side's other
pieces. A first match, with Test80 512 (Bullet) on both sides, scored +16 ± 14 over 760 games at
5+0.05, with Ptnml [6, 74, 192, 94, 14] and no tablebases. The later matches used the bundled Test80
512 and Syzygy tables. With December, the change took 10% more CPU time at depth 12.

At first, each thread kept its own corrections. That version did not show a clear gain with more
threads:

| Date | Threads | Opponent | Time control | Games | Elo (95%) | Ptnml(0-2) |
| --- | ---: | --- | --- | ---: | ---: | --- |
| 2026-12-30 | 4 | `v0.1.36` | 3+0.03 | 400 | -15 ± 19 | [6, 49, 102, 42, 1] |
| 2026-12-31 | 2 | `v0.1.36` | 5+0.05 | 2,000 | +7 ± 9 | [25, 216, 479, 254, 26] |
| 2026-12-31 | 4 | `v0.1.36`, held-out openings | 3+0.03 | 1,000 | +6 ± 12 | [14, 94, 268, 109, 15] |
| 2026-12-31 | 1 | `v0.1.36`, held-out openings | 3+0.03 | 1,000 | +11 ± 13 | [12, 104, 244, 121, 19] |

The threads share the hash table. A thread that finds another thread's result there skips a search,
so it never learned the correction from it. With four threads, the corrections changed about 15% fewer
pruning decisions. Now all threads share one set of corrections, as in Stockfish. With one thread, the
two versions search the same tree.

Before we played the shared version, we decided what it had to score. With two threads, the setting of
the live bot, the whole range had to be above 0. With four threads, the score had to be above 0 and the
lower end above -5 Elo. Both matches passed. The gain with four threads is not proven, because the range
includes 0. We did not play the two versions against each other.

## Lowering the network score

The December network scores the side to move too high in the bots' own games. We scored 3,058
quiet positions from those games twice, once with each side to move, and averaged the two scores.
The average was 61 cp for OxRequin and 18 cp for Stockfish 18. We then lowered every score by
40 cp through the 27 output biases. Nothing else changed.

| Date | Engine | Limit | Games | Elo (95%) | Ptnml(0-2) | Verdict |
| --- | --- | --- | ---: | ---: | --- | --- |
| 2026-12-29 | `c82b9c9` with a node limit added | 40,000 nodes per move | 500 | +73 [+52, +95] | [6, 34, 93, 84, 33] | Screening |
| 2026-12-29 | `v0.1.33` | 10+0.1 | 800 | +18 [+5, +32] | [9, 69, 208, 99, 15] | Undecided. The 0/+5 SPRT ended at LLR 0.97. |
| 2026-12-30 | `v0.1.35` | 10+0.1 | 800 | +17 [+3, +30] | [7, 80, 194, 106, 13] | Passed |

Both sides ran the same executable with one thread and a 32 MB hash table. No two matches shared
an opening.

The SPRT was the wrong test for 800 games. To pass within 800 games, it needed a gain of about
50 Elo. At the gain we measured, it needed about 2,400 games. Before the third match, we wrote a new
rule: play all 800 games, and pass if the whole 95% range is above 0. We did not pool the matches.

We think the gain is smaller with real clocks because deeper searches depend less on this error.
We did not test other offsets, a separate offset for each piece count, or several threads.

We closed #54 without merging it, because Test80 replaces December. Compared with a reference search
on the same bot positions, Test80 512 scores the side to move 12 cp too high on average. December
scores it 97 cp too high. We have not tested an offset for Test80. Measure the offset again for every
new network.

## Tuning search settings together

Most single changes to these settings showed no gain in 800 games, so on 2026-12-28 we tuned
15 of them at once with SPSA. Each game pair moves every setting up or down by a small random
step for one side and the opposite way for the other side. The result then moves all the
settings a little toward the side that won.

- **Engine:** #49 on `v0.1.33`, plus follow-up history and capture history, with the December
  network and one thread.
- **Games:** 12,000 pairs at 2+0.02, from the first 1,500 positions of
  `bin/balanced-2000.epd`. The two matches used the same positions.
- **Step sizes:** we chose them so that each setting's step should cost about 1 to 2 Elo. In a
  simulation, much smaller steps recovered less than half of the possible gain.
- **Verdict:** we fixed the two matches before the tuning started and used the settings from
  the last pair, rounded.

| Setting | #49 | Tuned |
| --- | ---: | ---: |
| Reverse futility margin per ply | 170 | 174 |
| Futility margin, fixed part | 160 | 29 |
| Futility margin per ply | 110 | 93 |
| Futility margin per 1,000 history points | 0 | 21 |
| Quiet moves may lose, per ply | 129 | 122 |
| Captures may lose, per depth² | 40 | 52 |
| Late move reduction, fixed part | 0.75 | 0.82 |
| Late move reduction, divisor | 2.25 | 2.4 |
| History points per ply of reduction | 6,000 | 5,400 |
| History bonus for the move that causes a cutoff | 100% | 131% |
| History penalty for the moves tried before it | 100% | 157% |
| Weight of reply history | 100% | 127% |
| Weight of follow-up history | 0% | 65% |
| Weight of capture history | 0% | 89% |
| Aspiration window | 100 | 120 |

The percentages are relative to the bonuses and weights in #49. The tuning started follow-up
and capture history at 50%, and the history part of the futility margin at 8.

History can now change a late move reduction by up to three plies instead of two. We set that
limit by hand and did not tune it.

We think most of the gain comes from the futility margin, because it moved the most and now
depends on the history of the move. We did not test the settings one by one. The tuned engine
searches fewer nodes per second (2.1 million instead of 3.5 million), because it skips many
moves without counting them as nodes. In one second it still searched 0.75 plies deeper over
60 positions. Do not compare its speed with older engines by nodes per second.

Tune again after a new network, because the margins depend on the scale of the evaluation.

## Networks before Test80

We trained these networks from human games on Lichess and scored each position with Stockfish 19
at 5,000 nodes. Test80 replaced all of them. The
[training folder at `v0.1.36`](https://github.com/jamestjw/oxrequin/tree/v0.1.36/training) has
the full reports, the commands, and the scripts.

| Network | Hidden units | Activation | Outputs | Training positions | SHA-256 |
| --- | ---: | --- | ---: | ---: | --- |
| Pilot | 128 | CReLU | 1 | 80,200 | `f7fd274f5c10` |
| Second generation | 128 | SCReLU | 1 | 847,418 | `48d8064de169` |
| September | 128 | SCReLU | 8 | 1,271,265 | `281303d9e4b5` |
| October | 128 | SCReLU | 27 | 1,695,298 | `94f515a5f3af` |
| November | 128 | SCReLU | 27 | 3,009,026 | `fcc078b9b596` |
| December | 128 | SCReLU | 27 | 5,126,662 | `7fdd6a4285b5` |

The table below lists the matches up to October. Later matches are in
[Changes that worked](#changes-that-worked). Classical is the hand-written evaluation at `98a3880`.
The first match reached its game limit without a decision. The others passed their SPRT.

| Match | Time control | Games | Elo (95%) | Ptnml(0-2) |
| --- | --- | ---: | ---: | --- |
| Second generation against classical | 5+0.05 | 3,000 | +13 ± 11 | [236, 213, 523, 259, 269] |
| September against classical | 5+0.05 | 650 | +116 ± 26 | [26, 28, 92, 68, 111] |
| September against classical, held-out openings | 30+0.3 | 492 | +156 ± 29 | [8, 21, 63, 64, 90] |
| October against September | 5+0.05 | 1,176 | +54 ± 17 | [41, 102, 192, 141, 112] |
| October against classical | 5+0.05 | 500 | +162 ± 31 | [13, 15, 64, 57, 101] |
| October against classical, held-out openings | 30+0.3 | 416 | +204 ± 33 | [3, 11, 48, 55, 91] |

The next table shows what each change did to the prediction loss. The loss is the mean squared
difference from Stockfish after `sigmoid(cp / 200)`. A lower loss does not prove that a network
plays better. Compare losses only within one row, because the rows use different positions.

| Change | Loss before | Loss after | Result |
| --- | ---: | ---: | --- |
| Square the clipped activation (SCReLU instead of CReLU) | 0.013890 | 0.013520 | Kept. It helped at all three seeds. |
| 256 hidden units instead of 128, on 847,418 positions | 0.013520 | 0.013805 | Rejected. It was worse at all three seeds. |
| 256 hidden units instead of 128, on 5,126,662 positions | 0.010278 | 0.009708 | Not played. Test loss fell by 5.55%. Later, [wider Test80 networks](training/test80.md#match-results) won their matches. |
| Mix 10% of the game result into the target | 0.015255 | 0.015349 | Rejected. The change in loss was [-0.000012, +0.000202] (95%) at one seed. |
| 1,271,265 positions instead of 847,418, with eight outputs | 0.014022 | 0.013110 | Kept. Median of three seeds. |
| Eight outputs instead of one, on 1,271,265 positions | 0.013134 | 0.013110 | Kept. No clear change overall. With 6 to 12 pieces, the loss fell at all three seeds. |
| Train for 60 epochs instead of 30, without reflection | 0.013110 | 0.013535 | Rejected. It was worse at all three seeds. |
| Flip the files of random positions, and train for 60 epochs | 0.014655 | 0.014006 | Kept. The change in loss was [-0.000926, -0.000373] (97.5%). |
| Mix 15% of the classical score into the network score | 0.014655 | 0.014409 | Rejected. The engine searched 11% fewer nodes per second. |
| [Interpolate 27 outputs](training/architecture.md#choose-the-output) from the eight | 0.012474 | 0.012394 | Kept. The change in loss was [-0.000122, -0.000038] (97.5%). |
| 5,126,662 positions instead of 3,009,026 | 0.010942 | 0.010278 | Kept. This is December against November. |

## Training changes that showed no gain

| Date | Change | Games | Elo (95%) | Ptnml(0-2) | Likely reason, and when to retry |
| --- | --- | ---: | ---: | --- | --- |
| 2026-12-27 | Train November for 120 epochs instead of 60 on `v0.1.27` at 5+0.05 | 2000 | +0.17 [−10.95, +11.30] | [71, 237, 381, 242, 69] | Not known. Test loss fell 1.65%. Retry if a larger dataset still gives the lowest validation loss at the last epoch. |
| 2026-12-28 | Replace 450,000 November training positions with quiet positions after two random moves | 0 | No match | No match | We stopped after validation. The upper 95% bounds on the increase in loss exceeded the 1% limit at both seeds. The bounds were 1.69% for seed 126 and 1.50% for seed 127. Retry with positions from search. |
| 2026-12-30 | Mix 10% of the game result into the Test80 target, `v0.1.36` at 5+0.05 | 3,000 | -12 ± 8 | [67, 378, 686, 332, 37] | See below. The SPRT was undecided, but the range is below 0. |
| 2026-12-30 | Mix 30% of the game result into the Test80 target, `v0.1.36` at 5+0.05 | 2,026 | -20 ± 9 | [57, 255, 476, 199, 26] | See below. The SPRT rejected the change. |

For the two game-result networks, we trained Test80 512 again with the same recipe and seed. The
target was the sigmoid of the score plus a share of the result (win 1, draw 0.5, loss 0). The
opponent was the bundled network, and both sides used Syzygy tables. We think the result of a whole
game adds noise, because later moves often decide it. We trained one network per share. Retry with
data whose scores come from a shallower search, or raise the share only for late positions.

On 2026-12-28 we tried a 500-node Stockfish search to skip positions
where the best move was a capture or promotion. On 2,048 positions from
203 January games, the filter discarded 37 of the 820 usable labels.
It retained 95.49%, below the 99% target. Measured time rose from 52.33
to 69.64 seconds. We kept the full 5,000-node search.

## Search changes that showed no gain

### With an NNUE network

Each change played a match against `834e981`, which includes futility pruning. Unless the row says
otherwise, the matches used the November network and one thread at 3+0.03.

| Date | Change | Games | Elo (95%) | Ptnml(0-2) | Likely reason, and when to retry |
| --- | --- | ---: | ---: | --- | --- |
| 2026-12-27 | Futility margin 110 + 80 per ply, instead of 160 + 110 | 800 | +2 [-14, +19] | [24, 91, 164, 98, 23] | Strength changes little near the current margin. Retry if a new network changes the scale of the evaluation. |
| 2026-12-28 | Futility margin 80 + 110 per ply | 800 | +3 [-13, +19] | [17, 98, 169, 93, 23] | Same reason as the 110 + 80 margin. |
| 2026-12-28 | Futility margin 220 + 145 per ply | 800 | -8 [-24, +8] | [19, 105, 171, 85, 20] | Same reason as the 110 + 80 margin. |
| 2026-12-28 | Futility pruning with `futility_max_depth` 14 and `futility_max_reduced_depth` 8, instead of 8 and 5 | 800 | -4 [-20, +11] | [20, 96, 177, 88, 19] | We think the extra plies prune few moves, because the margin grows with depth. |
| 2026-12-28 | Larger late move reductions: 1.0 + log(depth) × log(move index) / 2.0, instead of 0.75 and 2.25 | 800 | -3 [-20, +13] | [20, 111, 147, 101, 21] | Not known. |
| 2026-12-27 | Singular extensions from depth 7, margin 2 × depth, together with unclipped scores | 800 | -6 [-23, +11] | [22, 117, 140, 95, 26] | We think the search at 3+0.03 is too shallow for this rule, which costs extra nodes. Retry at a longer time control. |
| 2026-12-27 | Return scores outside the alpha-beta window instead of clipping them. Opponent: `727bc5d`, before futility pruning | 1400 | -1 [-14, +13] | [45, 184, 248, 174, 49] | We think few search rules use the more precise hash table scores. |
| 2026-12-27 | Search one ply less when there is no hash move, from depth 4. Opponent: `727bc5d` | 800 | +5 [-12, +22] | [21, 103, 143, 109, 24] | Not known. |
| 2026-12-28 | Null move reduction of 3 + depth / 3, instead of 3 | 800 | +7 [-9, +24] | [19, 93, 161, 106, 21] | Not known. Retry at a longer time control, where the reduction applies at greater depths. |
| 2026-12-28 | Null move reduction of 3 + depth / 3 + (eval - beta) / 200, with the last term capped at 3, instead of 3 | 800 | 0 [-16, +17] | [22, 104, 151, 97, 26] | Not known. |
| 2026-12-28 | Late move pruning up to 6 plies from the leaves after 3 + depth² moves, instead of only at 2 plies after 4 moves | 800 | +1 [-16, +17] | [22, 100, 154, 102, 22] | We think futility pruning already skips most of these moves. |
| 2026-12-28 | Keep the PV flag when a later move is searched again with the full window | 800 | -15 [-32, +2] | [32, 100, 152, 102, 14] | We think the larger tree costs more than the PV search gains. An earlier match scored +12, so the two disagree. |
| 2026-12-28 | Extend checked nodes only when the remaining depth is 0, instead of always | 800 | -19 [-37, -2] | [34, 111, 141, 93, 21] | Weaker. The engine needs check extensions at every depth. |
| 2026-12-28 | Raise the first factor in `Time_control.soft_scale` from 0.86 to 1.0, which spends more time on each move | 800 | +9 [-7, +24] | [17, 88, 169, 110, 16] | Not known. A second match at 10+0.1 did not show a gain. See the next group. |
| 2026-12-28 | One more ply of late move reduction at expected cut nodes | 800 | +14 [-3, +31] | [20, 92, 157, 97, 34] | Not known. A second match on top of #44 did not repeat the gain. See the next group. |
| 2026-12-28 | ProbCut from depth 5, margin 220 | 800 | +1 [-16, +18] | [26, 96, 155, 95, 28] | Not known. The classical version did not show a gain either. |
| 2026-12-28 | Razoring to depth 4, margin 300 + 200 × depth² | 756 | -31 [-49, -13] | [35, 107, 144, 74, 18] | Weaker. The SPRT rejected it. We think it misses quiet moves that recover the score, because it also solved one tactics position fewer. |
| 2026-12-28 | When the static evaluation is above its value two plies earlier, prune earlier with a 170 smaller reverse futility margin. Otherwise, reduce late quiet moves by one more ply | 800 | -17 [-33, 0] | [25, 118, 148, 88, 21] | We think the extra reduction is too large, because the depth 12 tree shrank by 36%. The classical version also scored below 0. Retry the two parts separately. |
| 2026-12-28 | Search one ply less when there is no hash move, from depth 4 | 800 | +7 [-9, +23] | [22, 87, 163, 109, 19] | Not known. Both matches scored slightly above 0. Retry with more games. |

Each change in this group played a match against `5d8fdb6`, which also searches equal captures
early (#44). The matches used the November network and one thread at 3+0.03.

| Date | Change | Games | Elo (95%) | Ptnml(0-2) | Likely reason, and when to retry |
| --- | --- | ---: | ---: | --- | --- |
| 2026-12-28 | Null move reduction of 3 + depth / 3, together with one ply less when there is no hash move from depth 4 | 800 | +7 [-9, +23] | [13, 98, 173, 92, 24] | Not known. The depth 11 tree shrank by 35%. Retry at a longer time control. |
| 2026-12-28 | One more ply of late move reduction at expected cut nodes, second match | 800 | -2 [-17, +14] | [17, 96, 179, 90, 18] | We think the +14 in the first match was luck. |
| 2026-12-28 | Skip quiet moves that lose more than 90 per ply, instead of 129 | 800 | +4 [-12, +20] | [17, 98, 167, 94, 24] | Not known. |
| 2026-12-28 | Search quiet checks on one quiescence ply, instead of two | 800 | -10 [-26, +6] | [21, 109, 163, 86, 21] | Not known. |
| 2026-12-28 | Skip captures that lose more than 25 × depth², instead of 40 × depth² | 800 | -9 [-25, +7] | [24, 97, 168, 97, 14] | Not known. |
| 2026-12-28 | Raise the first factor in `Time_control.soft_scale` from 0.86 to 1.0, at 10+0.1 | 600 | +1 [-16, +18] | [11, 65, 144, 71, 9] | We think the current clock use is close to right. |
| 2026-12-28 | Reverse futility margin of 210 per ply, instead of 170 | 1600 | +11 [-1, +22] | [40, 171, 335, 208, 46] | Two matches together. The next row did not confirm the gain. |
| 2026-12-28 | Reverse futility margin of 210 per ply, at 10+0.1 with the October network | 1964 | +6 [-4, +15] | [35, 214, 446, 258, 29] | Not confirmed. The SPRT was undecided (LLR 0.70) when we stopped it 18 pairs before the cap. We think any gain is about 5 Elo, too small for a match of this size to show. |
| 2026-12-28 | Reverse futility margin of 250 per ply, instead of 170 | 800 | -7 [-23, +10] | [32, 88, 164, 95, 21] | We think it prunes too little. |
| 2026-12-28 | Reverse futility margin of 130 per ply up to depth 8, instead of 170 up to depth 6 | 800 | -21 [-37, -5] | [25, 117, 156, 85, 17] | Weaker. We think it cuts positions where the lead is too small. |

Each change in this group played a match against `fbf9609`, which includes the history changes
from #49. The matches used the December network and one thread at 3+0.03.

| Date | Change | Games | Elo (95%) | Ptnml(0-2) | Likely reason, and when to retry |
| --- | --- | ---: | ---: | --- | --- |
| 2026-12-28 | Follow-up history: a second reply table, which scores a quiet move by the side's own previous move | 800 | +6 ± 16 | [10, 108, 161, 100, 21] | We think a gain is possible but too small for 800 games to show. The joint tuning later kept it at 65% weight. |
| 2026-12-28 | Capture history: order captures by victim value plus a history by piece, square and victim, with a bonus or penalty at each cutoff | 800 | +9 ± 15 | [18, 81, 183, 99, 19] | Same reason as follow-up history. The joint tuning later kept it at 89% weight. |
| 2026-12-28 | Follow-up history and capture history together | 800 | -3 ± 16 | [23, 96, 166, 96, 19] | We think the other settings did not fit the larger history scores. The extra lookups cost about 2% more instructions per node. |
| 2026-12-28 | Stronger effect of history on late move reductions: one ply for each 4,000 points up to three plies, instead of 6,000 and two | 800 | +1 ± 16 | [18, 98, 170, 91, 23] | We think strength changes little near the values from #49. The joint tuning chose 5,400. |

Each change in this group played a match against `a2ca0d4` (`v0.1.32`). The matches used the December
network and one thread at 3+0.03.

| Date | Change | Games | Elo (95%) | Ptnml(0-2) | Likely reason, and when to retry |
| --- | --- | ---: | ---: | --- | --- |
| 2026-12-28 | Scale the network's evaluation by total material, as Stockfish does: multiply by (90649 + material) / 108649 | 408 | -3 [-25, +18] | [8, 51, 91, 45, 9] | Not known. We set a rule before the match to stop halfway if the score was below 0. The depth 11 tree grew by 19%. |
| 2026-12-28 | Shrink the network's evaluation as the 50-move counter grows, as Stockfish does: subtract eval × counter / 189 | 800 | +6 [-11, +23] | [23, 88, 167, 96, 26] | We think few games reach a high counter, so any gain is too small for this match to show. |
| 2026-12-28 | Return beta when the hash table holds a lower bound of at least beta + 250 from at most 4 plies less depth, as Stockfish does | 0 | No match | No match | The rule almost never applies. It changed the depth 12 node count by 0.005%, so we did not play a match. |
| 2026-12-28 | Skip captures up to 6 plies from the leaves in non-PV nodes when eval + 200 + 130 × (depth - 1) + the captured piece's value is at most alpha | 402 | -15 [-37, +8] | [8, 62, 82, 37, 12] | We stopped halfway by the same rule. The depth 12 tree shrank by 32%. We think the margin is too small and skips useful captures. The next row uses a larger one. |
| 2026-12-28 | The same rule for captures, with a margin of 400 + 200 × (depth - 1) | 800 | -2 [-19, +15] | [24, 103, 152, 96, 25] | The depth 12 tree shrank by 16%. We think the static exchange rule already skips most captures that are safe to skip. |

The next change is a speedup. It uses each quiet move's history score from the sort instead of looking
it up again, and drops futile quiet moves before the sort. The first two matches played against
`124f920` with the December network. The last two played against `736688b` with the Test80 network.
Each match used openings that the earlier ones did not.

| Date | Time control | Threads | Games | Elo (95%) | Ptnml(0-2) | Outcome |
| --- | --- | ---: | ---: | ---: | --- | --- |
| 2026-12-30 | 3+0.03 | 1 | 800 | +13 [-3, +29] | [16, 89, 160, 119, 16] | Positive, so we played the second match. |
| 2026-12-30 | 10+0.1 | 1 | 1600 | +12 [+2, +23] | [22, 164, 389, 186, 39] | Not confirmed. The SPRT for [0, 10] had to accept within 800 pairs, and it ended undecided at 1.99 of 2.94. |
| 2026-12-30 | 3+0.03 | 1 | 800 | +6 [-9, +20] | [11, 93, 183, 98, 15] | No clear gain. We think the larger network leaves less time to save. |
| 2026-12-30 | 3+0.03 | 4 | 400 | +3 [-17, +24] | [6, 46, 92, 50, 6] | No sign of a problem with several threads. |

With the Test80 network, the change runs 8% fewer instructions to reach depth 11 on 160 positions. The
tree size stays the same within the ±3% error. On an ARM Neoverse V3 it takes 11% less time than
`736688b` to reach depth 12 on 100 positions. Picking the best quiet move only when the search needs it,
instead of sorting them all, ran 11% more instructions.

Each change below played a match against `v0.1.27`, which has no futility pruning. Unless the row says
otherwise, the matches used the October network and one thread at 5+0.05.

| Date | Change | Commit | Games | Elo (95%) | Ptnml(0-2) | Likely reason, and when to retry |
| --- | --- | --- | ---: | ---: | --- | --- |
| 2026-12-27 | Null move reduction of 2 + depth / 4 + (eval - beta) / 208, with the last term capped at 2, instead of 3 | `c062eab` | 600 | -1 ± 19 | [14, 79, 120, 68, 19] | We think this formula reduces too little at low depths, where it often gives less than 3 plies. Try a formula that always reduces by at least 3. |
| 2026-12-27 | Search equal exchanges in quiescence | `9dd1ff6` | 600 | +2 ± 20 | [20, 72, 109, 83, 16] | Not known. |
| 2026-12-27 | Widen the aspiration window after unstable iterations and retry only the failed side | `37485e6` | 600 | +6 ± 19 | [11, 78, 120, 71, 20] | Not known. We rejected a starting width of 48 because it raised failed attempts in the benchmark from 17 to 31. |
| 2026-12-27 | Order quiet moves in arrays instead of lists | `ce0615d` | 600 | -2 ± 18 | [12, 79, 127, 65, 17] | The benchmark ran about 11% faster. A gain in Elo from that speed is probably too small for 600 games to show. |
| 2026-12-27 | Keep the previous best root move second | `e33c4ba` | 600 | +4 ± 21 | [19, 78, 106, 71, 26] | Not known. |
| 2026-12-27 | Keep the PV flag when a later move is searched again with the full window | `1ed53d1` | 600 | +12 ± 19 | [14, 63, 130, 75, 18] | Not known. The search visits 4% more nodes. |
| 2026-12-27 | Correct the evaluation from earlier search results by pawn structure | `f370c49` | 2400 | +18 ± 10 | [60, 256, 470, 327, 87] | The gain was not confirmed at 30+0.3. See the next row. |
| 2026-12-28 | Correct the evaluation by pawn structure, at 30+0.3 | `f370c49` | 1000 | +7 ± 14 | [17, 115, 228, 112, 28] | We think the gain shrinks as the search gets deeper. |

### With the classical evaluation

These matches ran on 2026-12-26 with one thread at 3+0.03. The opponent already reduced
late quiet moves at the root and at PV nodes. We stopped the matches by hand before the
SPRT reached a decision, so the results do not prove a loss. Retry these ideas once the
NNUE network is final, because their margins depend on the evaluation.

| Change | Games | Elo (95%) | Ptnml(0-2) |
| --- | ---: | ---: | --- |
| Quiescence probes and stores the transposition table | 922 | +7 [-8, +23] | [29, 100, 189, 108, 35] |
| Quiescence probes and stores the transposition table, with an interim NNUE network in both engines | 1196 | +1 [-13, +15] | [38, 151, 207, 173, 29] |
| Razoring to depth 3, margin 500 + 300 × depth² | 304 | +2 [-28, +33] | [12, 40, 48, 38, 14] |
| ProbCut from depth 5, margin 230 | 1282 | -1 [-15, +14] | [55, 146, 230, 166, 44] |
| Two more plies of reduction at expected cut nodes | 1138 | -2 [-17, +13] | [45, 145, 201, 128, 50] |
| Quiescence skips captures that stay 340 below alpha | 660 | -3 [-22, +17] | [27, 74, 127, 81, 21] |
| Singular extensions from depth 8, margin 4 × depth | 1032 | -4 [-19, +12] | [39, 129, 187, 126, 35] |
| Reduce captures that lose material | 1034 | -13 [-29, +3] | [42, 140, 186, 113, 36] |
| Prune earlier when the evaluation is improving, reduce more when it is not | 152 | -25 [-68, +17] | [10, 16, 30, 15, 5] |

In the cut-node match, 14 games ended in a loss on time when the machine ran out
of memory.

### Quiet move history

PR #49 makes two changes to how the engine scores quiet moves:

- **Stronger move history** gives larger bonuses, keeps the table between moves, and lets
  the score change a late move reduction by up to two plies.
- **Reply history** adds a second table, which scores a quiet move by the move it answers.

Before that PR we tested the two parts together on older engines, each part alone, and a
third idea, the **counter-move slot**, which tries one remembered reply after the killers.
We left the slot out. The matches against `98a3880` used the classical evaluation, ran on
2026-12-25, and came before late move reductions at the root and at PV nodes. The first
three rows passed their SPRT. The others reached their game limit without a decision.

| Change | Opponent | Time control | Games | Elo (95%) | Ptnml(0-2) | Likely reason, and when to retry |
| --- | --- | --- | ---: | ---: | --- | --- |
| Both history changes, with the November network, on 2026-12-28 | `v0.1.27` | 5+0.05 | 1262 | +38 ± 12 | [11, 115, 275, 187, 43] | The old bonuses were so small that history changed about 0.1% of the reductions. |
| Both history changes, with the December network, on 2026-12-28 | `v0.1.27` | 5+0.05 | 1570 | +33 [+22, +45] | [29, 151, 308, 235, 62] | Same reason as above. |
| Both history changes | `98a3880` | 5+0.05 | 1050 | +30 ± 16 | [37, 91, 198, 143, 56] | Same reason as above. |
| Stronger move history | `98a3880` | 5+0.05 | 1200 | +15 ± 15 | [44, 141, 197, 155, 63] | Same reason as above. |
| Reply history | Stronger move history | 5+0.05 | 1200 | +7 ± 15 | [51, 136, 209, 145, 59] | Quiet moves cause only about 7% of the cutoffs, so better ordering has little to improve. |
| Reply history | Stronger move history | 10+0.1 | 1000 | +3 ± 15 | [20, 137, 194, 112, 37] | Same reason as the 5+0.05 match. |
| Counter-move slot | Both history changes | 5+0.05 | 1200 | -9 ± 15 | [59, 149, 205, 139, 48] | Not known. |

At depth 10, both history changes together searched about 5% more nodes than `98a3880` and
still won more games. Judge changes to move history by matches, not by node counts.

### In the original Requin engine

We ran these experiments before the port to OxRequin and have no match results for them:

- Requin got worse when the root scout loop stopped on the first aspiration fail-high.
- Requin got worse with late move pruning at depth one.
- The benchmark suite did not improve with history-aware reductions or continuation history.
- We removed futility pruning for whole nodes in June 2026 because it was unsound. PR #39
  tests each quiet move instead, and never skips a move that gives check.

Retry one of these ideas only with a specific hypothesis and a new baseline.

## Speed changes that showed no gain

On 2026-12-28 we tested an alternative AVX2 implementation of the
SCReLU output calculation. It preserved all 288 December depth-nine
searches across 29,114,678 nodes. We alternated the builds for 12 pairs
on each of two physical cores. Both 95% intervals for the main suite
included zero, so we kept the original implementation.

| December suite | CPU 0, median change in CPU time (95%) | CPU 1, median change in CPU time (95%) |
| --- | ---: | ---: |
| Main | −0.97% [−1.37%, +0.28%] | −1.49% [−2.96%, +0.77%] |
| Rule 50 | −2.04% [−2.55%, −1.62%] | −1.79% [−2.66%, −0.35%] |

These changes kept the search identical on eight positions at depth 12. The
table gives the change in instructions per node, which repeats exactly between
runs. We measured them on 2026-12-26 with an interim NNUE network and with the
classical evaluation.

| Change | NNUE | Classical |
| --- | ---: | ---: |
| Pick the best remaining move on demand instead of sorting the list | +1.0% | +0.9% |
| Run static exchange evaluation only when a capture's turn comes | +0.8% | +1.0% |
| Store the board as eight words instead of a string | +0.7% | +0.3% |
| Sort moves as integers that hold the score and the move | +0.2% | +0.1% |
| Reuse the position when a move is searched again | +0.2% | +0.1% |
| Skip slider lookups when no slider shares a line with the square | +0.1% | +0.1% |
| Read late move reductions from a table | -0.4% | -0.3% |
| Unbox the keys in the position state | -0.4% | -0.3% |
| Update each bitboard once per piece instead of once per square | -0.4% | -0.3% |

The last three save a little, but not enough to justify the extra code.

Different minor heap sizes and compiler settings for inlining did not help
either. Small edits can change what the compiler inlines, so count instructions
after every change.

On 2026-12-28 we tried three settings on `a2ca0d4` or on the faster search above. None of them helped
on x86-64:

- `-unsafe`, which should remove bounds checks, did not change the instruction count.
- 2 MB memory pages for the hash table did not change the cycles per node. The search misses the
  address cache only about once per node. We did not test this on ARM.
- A minor heap of 16k to 64k words, instead of 256k, ran 4% to 13% more instructions. A heap of
  1M words ran the same number. Neither showed a gain in cycles.

## Speed changes that worked

On 2026-12-28 we made five changes that keep the search identical. On two GitHub ARM runners
(Neoverse N2), 12 searches with 8.9 million nodes in total took 4.33 s instead of 4.91 s, and
3.42 s instead of 3.75 s (medians of seven runs). That is 13% and 10% more nodes per second. On
x86-64 the engine ran 3,290 instructions per node instead of 3,857. After each of the first steps,
the count was:

| Change | Instructions per node, x86-64 |
| --- | ---: |
| `main` at `a2ca0d4` | 3,857 |
| Order quiet moves in arrays instead of lists | 3,724 |
| Copy, subtract and add a moved piece's network rows in one pass. Compare integers without the generic C function | 3,481 |
| Read the logarithms for late move reductions from a table | 3,430 |
| Check futility before static exchange | 3,308 |

We compared three ways to order quiet moves in an earlier run on two ARM runners. With two arrays,
one for moves and one for scores, the engine was 7% to 9% slower than with one array that packs
each move and its score into an integer. With lists it was 1.5% to 2.6% slower. We then split the
packed version into a sort and a visit to make it readable, which cost about 1% on ARM. Time every
speed change on ARM too, because the bots run there.

On 2026-12-28 we asked GCC for `-O3` in the network functions on ARM, as we already did on
x86-64. Before that, the arm64 image used no vector instructions there. On one core of a
Neoverse N2, five searches with 7.36 million nodes in total took 4.17 s instead of 6.27 s
(medians of five runs), which is 50% more nodes per second. The searches were identical.
Hand-written NEON code took 4.01 s, about 4% less. We left it out because it needs separate
code for ARM.

The port from Requin `ffee5e9` with OCaml 5.3 and Flambda to OxCaml made the benchmark 8.58 times
as fast. Median CPU time fell from 2.161 s to 0.252 s. Both builds searched the same 676,278 nodes.

On 2026-12-16, computing piece counts and slider masks from bitboards, assembling check
information once per move, and inlining the per-piece evaluation loop reduced
median search CPU time compared with `simplify-engine` at `e2c9cd5`.
Six pairs of release runs on one Linux x86-64 core produced these results:

| Suite | Baseline, ms (range) | Optimized, ms (range) |
| --- | ---: | ---: |
| Main | 250.9 (249.3 to 253.4) | 210.9 (210.3 to 212.1) |
| Rule 50 | 181.9 (181.0 to 182.8) | 156.8 (156.0 to 157.2) |

All 38 positions kept the same move, score, depth, and node count.
The post-change CPU profile still showed piece evaluation, move execution,
and garbage collection as major costs.

## Bishop and knight against a lone king

After `3.Nxg2` in `8/8/2KB4/7k/8/4N3/6p1/8 w - - 0 3`, the engine
could keep a winning position without making progress toward mate.
At the time, the image included only win, draw, and loss tables. The engine
skipped those probes once the halfmove clock was positive. Later builds added
[distance tables](#distance-tables-for-won-endings).

For these four pieces only, the static evaluator starts from the bishop
and knight values. It rewards driving the lone king toward a corner of
the bishop's color (80 per step) and an edge (48), and bringing the
attacking king (32) and knight (12) closer. This replaces either NNUE or
classical evaluation. Search still has to find the mate.

For example, after `3.Nxg2` the bishop on d6 covers dark squares, so
White wants the black king near a1 or h8. Here are two legal replies,
in internal units from White's perspective:

| Reply | Material | Corner | Edge | King | Knight | Static score |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `3...Kg5` | 1,606 | 240 | 96 | 96 | 48 | 2,086 |
| `3...Kh6` | 1,606 | 400 | 144 | 64 | 36 | 2,250 |

We tested the evaluation alone on `v0.1.29` with November weights,
one thread, 24 MB hash, depth ten and 145 Syzygy WDL tables. Both
attackers faced the same unmodified defender from each winning start.
We alternated which attacker went first. These paired conversion tests
measure checkmates within 100 halfmoves. They cannot estimate Elo.

| Date | Starts | Games | Original mates | New mates | Gains / losses | Two-sided sign test |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 2026-12-28 | Screening | 128 | 5/64 | 64/64 | 59 / 0 | p = 3.47 × 10⁻¹⁸ |
| 2026-12-28 | Replication | 256 | 15/128 | 128/128 | 113 / 0 | p = 1.93 × 10⁻³⁴ |

The new evaluator preserved the tablebase win throughout every game.
The replication mates took 17–62 plies (median 38). The two
[inline tests](test/inline/regression_test.ml) use depth eight self-play
without external files. The old evaluator fails both. The tests first used depth
seven, where `2270d08` still misses 26 of 400 random mates, so an unrelated search
change could break them.
Repeat the wider conversion test after changing search or these weights.

## Distance tables for won endings

The WDL tables score every win the same, so the search had no reason to prefer a quick win. On
2026-12-30 LeaMoreau drew [a won game](https://lichess.org/AfRmV8jj) by the fifty-move rule. It
promoted to a rook twice, because a rook and a queen scored the same. With `v0.1.35` and no tables,
the engine chose a queen both times.

Of 1,391 bot games since 2026-12-10, 87 reached a WDL win and 85 were won. The two draws were queen
against rook, and two rooks against rook. A won ending ran past 40 of the 100 halfmoves only in those
two, bishop and knight against king, and rook and pawn against rook.

We added DTZ tables for all endings with three or four pieces, for rook and pawn against rook, and for
the endings that these can turn into. The 40 tables take 29 MB. All 145 take 588 MB. When the root has
a DTZ table, the engine searches only the moves that Fathom ranks best. It does not probe below that
root. Stockfish does the same.

We ran one build with and without the DTZ tables. The starts were random won positions from nine covered
endings, and positions from the two drawn games with their full history. The engine had one thread and
20 ms per move. Half of the defenders were Stockfish 18 with tables, and half always played the
longest resistance. A third of the random positions started close to the fifty-move limit.

| Date | Tables | Games | Mates | Draws |
| --- | --- | ---: | ---: | ---: |
| 2026-12-30 | WDL only | 122 | 29 | 93 |
| 2026-12-30 | WDL and DTZ | 122 | 120 | 2 |
| 2026-12-30 | WDL and DTZ, second set | 290 | 290 | 0 |
| 2026-12-30 | WDL and DTZ, third set | 182 | 182 | 0 |
| 2026-12-30 | WDL and DTZ, fourth set, on the merged code | 110 | 110 | 0 |

The two draws came from one position that needed 112 of the 100 allowed halfmoves, so it was already
drawn. We did not play an Elo match, because only roots with five pieces or fewer change. We expect
about one point in 1,400 games.

The build with DTZ tables lost none of 63 games from random drawn positions, against defenders of the
same two kinds. At depth 13, it searched 23 positions with more than seven pieces exactly like `main`.

We also tried to use the WDL tables only to reject moves that spoil the win. That did not help. It won
44 of 48 endings, the same as `v0.1.35`.

The endings without a DTZ table behave as before. In the 1,391 games, the longest of them
reached 31 halfmoves without a capture or pawn move.

## Other findings

- **No single pruning rule explains the remaining blunders.** On 2026-12-27 we took 31
  positions where the bot had blundered, and turned off one pruning rule at a time. The
  unchanged engine played 13 bad moves. The variants played between 11 and 18. Each
  search ran for 3 seconds with one thread and the November network.
- **Time remaining in losses.** In the losses we reviewed, the bot had about
  a quarter of its time left at the end.
- **A larger hash table showed no clear reduction in node count.** On
  2026-12-28 we searched 20 positions to depth 18 with one thread and the December network
  (median 6.5 million nodes). Compared with the default 24 MB, 256 MB changed the node count
  by +2% [-4%, +9%] and took 18% longer. We did not test reuse between moves or a match.
- **Protecting deep hash table entries does not clearly shrink the search.** On 2026-12-29 we kept an
  entry when a search at least 4 plies shallower reached the same position, unless the new score was
  exact, and advanced the age once per search instead of once per depth. Stockfish does both. On
  `c82b9c9` with one thread and the 24 MB default, the node count changed by -3.5% [-9.7%, +3.1%] on
  100 positions at depth 15. The age change alone changed it by +0.1% [-0.2%, +0.4%]. We did not play
  a match or test several threads. Retry with several threads or long searches.
- **Three threads suit a four-core ARM machine that also runs other programs.** On 2026-12-28 we
  searched 12 positions to depth 15 with `v0.1.31` on a Neoverse N2 with four cores. The table gives
  the median time of three runs. Runs with several threads vary by up to 30%. The bots tried
  three threads for a few hours. They went back to two, because we were not sure how many cores
  their node has. We did not play a match.

  | Cores busy with other work | 1 thread | 2 threads | 3 threads | 4 threads |
  | --- | ---: | ---: | ---: | ---: |
  | 0 | 24.9 s | 17.8 s | 16.5 s | 12.3 s |
  | 1 | 24.9 s | 17.3 s | 13.3 s | 15.0 s |
  | 2 | 25.1 s | 17.5 s | 20.0 s | 23.2 s |
