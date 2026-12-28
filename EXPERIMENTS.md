# Experiment log

This page records the experiments that tried to make OxRequin stronger or faster,
including the ones that failed. To run a match, follow [SEARCH_PERF.md](SEARCH_PERF.md).

## Use this log

Before you start an experiment, search this page for the idea. Repeat an old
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

`Ptnml(0-2)` counts game pairs by the candidate's score, from two losses to two wins.

If the Elo range includes 0, the match did not show a difference. The idea can still
have a small effect. An 800-game match can miss a gain of about 15 Elo.

A match that stops early because the SPRT accepted the change usually overstates
the gain.

## Changes that worked

Each match used one thread unless the row says otherwise.
We used November as a reference in the [network tests](training/december.md).
The Docker image switched directly from October to December.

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
| 2026-12-27 | November `fcc078b9b596` vs October on `v0.1.27` | 5+0.05 | 812 | +74 [+56, +93] | [17, 56, 141, 124, 68] | None |
| 2026-12-27 | November vs October on `v0.1.27` | 30+0.3 | 734 | +74 [+56, +92] | [6, 52, 139, 123, 47] | None |
| 2026-12-28 | December `7fdd6a4285b5` vs November on `v0.1.27` | 5+0.05 | 1354 | +45 [+30, +60] | [46, 120, 224, 188, 99] | #45 |
| 2026-12-28 | December vs November on `v0.1.27`, fresh openings | 30+0.3 | 914 | +55 [+40, +71] | [9, 71, 181, 159, 37] | #45 |

PR #37 made the search about 30% faster and kept its results the same. For the
experiments behind the networks, read the [training notes](training/README.md).

## Training changes that showed no gain

| Date | Change | Games | Elo (95%) | Ptnml(0-2) | Likely reason, and when to retry |
| --- | --- | ---: | ---: | --- | --- |
| 2026-12-27 | Train November for 120 epochs instead of 60 on `v0.1.27` at 5+0.05 | 2000 | +0.17 [−10.95, +11.30] | [71, 237, 381, 242, 69] | Not known. Test loss fell 1.65%. Retry if a larger dataset still gives the lowest validation loss at the last epoch. |
| 2026-12-28 | Replace 450,000 November training positions with quiet positions after two random moves | 0 | No match | No match | We stopped after validation. The upper 95% bounds on the increase in loss exceeded the 1% limit at both seeds. The bounds were 1.69% for seed 126 and 1.50% for seed 127. Retry with positions from search. |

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
| 2026-12-28 | When the static evaluation is above its value two plies earlier, prune earlier with a 170 smaller reverse futility margin. Otherwise, reduce late quiet moves by one more ply | 800 | -17 [-33, 0] | [25, 118, 148, 88, 21] | We think the extra reduction is too large, because the depth 12 tree shrank by 36%. The classical version also scored below 0. Retry the two parts separately. |
| 2026-12-28 | Search one ply less when there is no hash move, from depth 4 | 800 | +7 [-9, +23] | [22, 87, 163, 109, 19] | Not known. Both matches scored slightly above 0. Retry with more games. |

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

### In the original Requin engine

We ran these experiments before the port to OxRequin and have no match results for them:

- Requin got worse when the root scout loop stopped on the first aspiration fail-high.
- Requin got worse with late move pruning at depth one.
- The benchmark suite did not improve with history-aware reductions or continuation history.
- We removed futility pruning for whole nodes in June 2026 because it was unsound. PR #39
  tests each quiet move instead, and never skips a move that gives check.

Retry one of these ideas only with a specific hypothesis and a new baseline.

## Speed changes that showed no gain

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

## Speed changes that worked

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
The bundled Syzygy files report win, draw or loss. They give no distance
to mate, and we skip these probes once the halfmove clock is positive.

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
[inline tests](test/inline/regression_test.ml) use depth seven self-play
without external files. The old evaluator drew both at 100 plies.
At depth six the new evaluator still drew the Black attacking fixture.
Repeat the wider conversion test after changing search or these weights.

## Other findings

- **No single pruning rule explains the remaining blunders.** On 2026-12-27 we took 31
  positions where the bot had blundered, and turned off one pruning rule at a time. The
  unchanged engine played 13 bad moves. The variants played between 11 and 18. Each
  search ran for 3 seconds with one thread and the November network.
- **The bot does not lose because it runs out of time.** In its lost games, it had about
  a quarter of its clock left at the end.
