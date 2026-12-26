# OxRequin search performance

Start with the move picker. It sorts moves that a cutoff can prevent the
engine from ever searching. Try one change at a time and keep the position
API functional. Use the [benchmark instructions](README.md#compare-search-performance)
to compare against the current OxRequin build.

The port's Linux x86-64 CPU profile identified piece evaluation, transposition
table probes, garbage collection, move execution, and attack generation as
expensive paths. The order below favors small experiments that are
straightforward to verify. It does not predict speedups.

## Experiments in priority order

### 1. Defer sorting bad captures

[`Move_picker.fold_until`](lib/move_picker.ml) sorts both capture lists before
searching any good capture. Keep the bad captures in their original bucket
order until `Bad_captures`. Sort them only if the picker reaches that
stage. Preserve the current order for equal scores.

Count how many nonempty bad-capture buckets the search builds and how many it
consumes. If most go unused, check whether deferring the sort reduces CPU time
and allocation across the suite.

### 2. Generate quiet moves directly

The [quiet stage](lib/move_picker.ml) generates all legal moves and filters
out captures. Try [`MoveGen.QUIETS`](lib/movegen.ml) with the same legality
checks used for generated captures. Keep the separate evasion path.

First test that draining the picker returns every legal move exactly once.
Include castling, pinned pieces, en passant, and all four promotion choices
with and without a capture. `CAPTURES` includes noncapturing queen promotions,
while `P.is_capture` does not. Check for duplicates before optimizing. If a
bug fix changes node counts, verify it separately and establish a new baseline.
Perft alone does not exercise the search picker.

### 3. Reduce temporary allocations in evaluation

[`evaluate_pieces`](lib/evaluation.ml) folds mobility bonuses and pawn threats
into a midgame and endgame score. Profile allocations in that fold first.
If intermediate scores escape to the heap, try an OxCaml unboxed accumulator
or a local allocation that cannot escape the call. Keep the existing score
type at the evaluation boundary.

Compare evaluations on the same positions before running search. Measure heap
bytes per node and CPU time. A smaller allocation count alone is not a win.

### 4. Copy the board once per move

[`remove_piece`, `move_piece`, and `put_piece`](lib/position.ml) each copy the
board. Captures, promotions, and castling can therefore copy it several times.
Try applying all square changes to one private buffer and publishing a single
immutable snapshot. Keep intermediate occupancy correct for check detection.

Test sibling positions created from the same parent. Compare each child's
board, legal moves, evaluation, and position, pawn, and material keys against
a freshly loaded FEN. Include promotion captures and en passant. Run depth-five
perft before keeping this change.

### 5. Improve transposition table locality

[`probe`](lib/transposition_table.ml) follows references from the cluster
array to a bucket and then to entries. Try storing keys contiguously so a
miss can skip loading the rest of each entry. Preserve full keys, explicit
occupancy for key zero, replacement order, and generation handling.

Compare cold searches and deeper searches separately. Record initialization
time, memory use, probe hits, and CPU time. A dense table can make long searches
faster while making short ones slower. Test colliding keys, clearing the table,
and replacing an entry without losing its saved move.

### 6. Reuse move-ordering storage per ply

[`ordered_moves_by_score`](lib/move_picker.ml) allocates scored pairs and lists.
If profiling still points here after the first two experiments, try a scratch
buffer per active ply. Score each move once and select the next move on demand.
Keep parent buffers intact during recursion, including quiescence search.

Compare the full move sequence against the list implementation, including ties.
Measure the number of moves scored versus searched and the cost of searching
every move in positions with few cutoffs.

## How to decide whether to keep a change

Run these commands from the project root. Save the baseline before editing.

```sh
opam exec -- dune build --profile release bin/bench.exe
baseline=$(mktemp -d)
cp _build/default/bin/bench.exe "$baseline/bench.exe"
```

After the change, use the same shell and compiler switch:

```sh
opam exec -- dune runtest
opam exec -- dune build --profile release bin/bench.exe bin/perft.exe
_build/default/bin/perft.exe suite 4
python3 bin/compare_bench.py "$baseline/bench.exe" _build/default/bin/bench.exe "$baseline/main"
python3 bin/compare_bench.py "$baseline/bench.exe" _build/default/bin/bench.exe "$baseline/rule50" --rule50
```

The script runs six pairs and swaps the run order after each pair. It saves
each run's output in a new directory. It stops if a position's result or node
count changes. Use it when a change should preserve the search tree.

- Run tests in the development profile so assertions execute. Use release
  binaries for timing. Profile in a separate run.
- For implementation changes, check the best move, score, completed depth,
  and node count for every position in the saved outputs. Report the median
  and range of `total_time` for each build. Treat a difference smaller
  than run-to-run variation as inconclusive.
- For hash or draw changes, also run both benchmark binaries with `rule50`.
  For setup-sensitive changes, add a deeper fixed-depth UCI search. The suite
  includes setup in every search, so short searches can overstate setup gains.
- For pruning or move-order changes, node counts can legitimately differ.
  Compare time to the same depth and check tactical results. Use controlled
  games to assess playing strength. NPS alone cannot establish an Elo gain.

## Benchmark output and port results

The 22-position suite mixes tactical and quiet middlegames, endgames,
promotions, and positions where a side is in check.

- `depth` is the actual completed depth. `requested_depth` is the configured
  limit. Forced mates can finish before that limit.
- `seldepth` is the deepest ply reached from the root, including quiescence
  search. It counts actual plies, not depth reductions.
- Search counters are cumulative across the search, including earlier depths
  and failed aspiration-window attempts. `nodes = main_nodes + qnodes` counts
  function entries in main search and quiescence search.
- `aspiration_retries` counts failed root aspiration attempts.
  `aspiration_nodes` is the subset of total nodes spent in those attempts.
- Benchmark `time` and `total_time` are CPU seconds for complete searches,
  including setup. NPS divides cumulative nodes by that interval. Suite NPS
  divides total nodes by total time, not an average of per-position rates.
- The benchmark runs one worker. Its search `info` callbacks use CPU time.
  With multiple workers, `info` uses wall time and includes the latest
  helper counts for nodes, tablebase hits, table probes and cutoffs.
  Depth, score, PV and move-ordering diagnostics come from the main worker.
- Search instrumentation reports fail-highs by stage, move-index bucket, and
  remaining depth. On the current suite, most occur at move index `0`, mainly
  in `hash`, `good_caps`, and `killers`.

The original Requin release build used OCaml 5.3 with Flambda. OxRequin used
OxCaml 5.4.0-ox9. Five alternating runs on the same Linux x86-64 host produced
these CPU times for all 22 positions, including search setup:

| Build | Median | Range |
| --- | ---: | ---: |
| Requin `ffee5e9` with Flambda | 2.161 s | 2.152 to 2.233 s |
| OxRequin | 0.252 s | 0.250 to 0.254 s |

Both builds searched 676,278 nodes and returned the same moves, scores, and
depths. The 8.58x speedup measures the whole port, including compiler changes.
The original profile spent much of its time shifting bits to find square
indices and looking up tree maps. The port uses trailing-zero counts and
fixed-size board lookups. The new profile showed piece evaluation,
transposition-table probes, and move execution as major remaining costs.

### Rule-50 hashing benchmarks

Search 16 endgame cases at depth 8, with halfmove clocks 14, 22, 54, and 94:

```sh
opam exec -- dune exec --profile=release bin/bench.exe -- rule50
```

Build a baseline executable before changing the mixer. Run both executables
several times and alternate the run order. Compare cumulative nodes, completed
depth, best move and score, and median CPU time. The output includes the parsed
starting `rule50` clock.

Small searches may not put enough pressure on the transposition table to show a
speed or node-count gain. Improved hash distribution alone does not show an Elo
improvement.

## Tactical regression suite

Compare two committed revisions from the repository root:

```sh
opam exec -- uv run --with chess==1.11.2 bin/tactics.py analysis/experiments/tactics-1 \
  --base origin/main --candidate HEAD --suite all --depth 7
```

Use a fresh directory. The default suite has 14 [EPD positions](test/fixtures/tactics.epd),
including the threefold game below. It includes the seven inline mating
tests, a benchmark mate, promotions, defense, a pawn ending and the Saavedra and Réti studies.
Pass `--suite path/to/file.epd` for one position per line with `bm` moves in
SAN and optional unique `id` strings. The optional `history` string lists UCI
moves from the starting position to the EPD position. Use `--movetime 200` for milliseconds
per search instead of fixed depth (default 7).

Each search starts a fresh OxRequin process. `tactics.json` saves the input,
acceptable moves and each completed iteration. A solve means the final move
is accepted. `first` records the earliest hit. `stable` begins the final
uninterrupted sequence of hits. The summary compares nodes and approximate CPU
milliseconds, calculated as nodes divided by reported NPS, through stability on
common solves.
Selective depth is null for revisions that omit it. `past_threefold` flags
excess PV moves independently of move accuracy. Treat gains and losses as
positions to investigate. This small suite cannot estimate Elo.

## Run a complete experiment

```sh
opam exec -- uv run --with chess==1.11.2 bin/experiment.py run analysis/experiments/run-1 \
  --base origin/main --candidate HEAD --depth 7 --repeats 3 --preset smoke --pairs 4
python3 bin/experiment.py history analysis/experiments
```

`run` uses the Fastchess requirements and options below, including optional
`--sprt`, and accepts the same tactical limits and suite as `tactics.py`.
It runs candidate Dune tests and depth-4 perft, alternates release benchmarks
(three samples per revision by default), then compares tactics and starts the
match with the same release engines. Failed checks and inconsistent benchmark
results within a revision stop the run. Differences between revisions and
tactical regressions are reported and allow the match to proceed.

`report.json` combines the checks, benchmark samples, tactical summary and
candidate match statistics. `history` reads these reports in creation order.
Use `resume` below for an interrupted match. The earlier stages are preserved.
Inspect the session log for the SPRT decision. Compare runs with the same
suite, limits and machine.

## Fastchess matches

On Linux or macOS, use Python 3.10+, Git, tar, the project's opam switch and
[Fastchess v1.8.3-alpha](https://github.com/Disservin/fastchess/releases/tag/v1.8.3-alpha).
Put the binary on `PATH` or pass `--fastchess /absolute/path/to/fastchess`
on both `start` and `resume`. Run from the repository root. Only use trusted
revisions and match directories: builds and Fastchess configurations run code.

```sh
git fetch origin main
opam exec -- python3 bin/experiment.py start analysis/experiments/check-1 \
  --base origin/main --candidate HEAD --preset smoke --pairs 4 --jobs 2
```

Choose a new directory per run. The launcher resolves the two commits before
building either one, extracts each into a temporary directory and builds
`bin/main.exe` with the same release toolchain. Uncommitted engine changes
are excluded. The candidate is always the first engine in the results.

| Preset | Limit per side | Use |
| --- | --- | --- |
| `smoke` (default) | 2 seconds + 20 ms/move | Check integration |
| `stc` | 5 seconds + 50 ms/move | Screen changes |
| `ltc` | 30 seconds + 300 ms/move | Confirm promising results |
| `depth` | Depth 10, no clock | Diagnose search differences |

Timed matches have no depth cap. `--pairs` counts openings, each played
twice with colors reversed. `--jobs` sets concurrent games. Fastchess shuffles
the book with `--seed` (default 126). Use the same seed, book and concurrency
for comparisons. Scheduling and clock variation can still change the games.

By default, Fastchess samples the first 1,500 positions in the balanced
book. Reserve the last 500 for confirmation with `--holdout --pairs 500`.
Both pools have equal counts per ECO group. Smaller random samples can vary.

Use `--book bin/balanced-2000.epd --pairs 2000` to play the entire book,
including the holdout. `--book` also accepts a custom EPD with one position
per line or a PGN with one `[Event ...]` tag per opening. Use PGN when
opening history matters for repetition. The launcher checks the entry
count, so check custom books for duplicate positions before running.

The [balanced book](bin/balanced-2000.epd) contains 400 positions from
each ECO group A–E, taken after eight moves from Stockfish's
[8moves_v3.pgn](https://github.com/official-stockfish/books/blob/37751b08db745aa02babfa74056dd1168b9da803/8moves_v3.pgn.zip)
([CC0](https://github.com/official-stockfish/books/blob/37751b08db745aa02babfa74056dd1168b9da803/LICENSE)).
Each consecutive block of five contains one opening from each group before
Fastchess shuffles the book. Stockfish 18 scored each start within ±60 cp
at depth 10. Each start has a unique pawn structure. Its legal continuations
through two plies share no position with those of any other opening in
the book. Later transpositions remain possible.

### Score pairs, not single games

Always judge a match by its pentanomial result. Both games of a pair share an
opening, so they are not independent. An opening that favors White often gives
each engine one win, which says nothing about their strength. Scoring the
pair as a whole removes that noise and gives correct error margins.

Fastchess prints the pair counts as `Ptnml(0-2)`, ordered by the candidate's
score over the two games: 0, 0.5, 1, 1.5 and 2 points. For example,
`[9, 26, 63, 66, 34]` means the candidate lost both games in 9 pairs and won
both in 34. The launcher always plays pairs and sets `-report penta=true`, so
the Elo error margins and the SPRT use these counts.

- Quote the pentanomial counts with every Elo or SPRT result.
- Do not calculate error margins or an SPRT from wins, losses and draws alone.
- If you run Fastchess directly, pass `-repeat` and keep `penta=true`.

### Run a sequential test

```sh
opam exec -- python3 bin/experiment.py start analysis/experiments/search-1 \
  --base origin/main --candidate HEAD --preset stc --jobs 4 \
  --pairs 1500 --sprt gain
```

SPRT is optional and requires a timed `stc` or `ltc`
preset. Fastchess uses paired results and normalized Elo (nElo):
`gain` tests 0 against +5, `non-regression` tests −5 against 0, both with
α = β = 0.05. Decide on bounds and maximum pairs before starting. If the
log-likelihood ratio reaches neither boundary by the cap, the test is
inconclusive. Small smoke runs can report undefined Elo estimates.

Press Ctrl-C once and let Fastchess save. An interrupted run can exit
nonzero. When `resume.json` exists, continue in the same directory:

```sh
python3 bin/experiment.py resume analysis/experiments/search-1
```

Keep the directory intact. The launcher checks the Fastchess executable,
saved engines, book, manifest and checkpointed match files before resuming.
There is no automatic recovery after a hard kill. `manifest.json` records
revisions, tool versions, checksums and match arguments. `match.json` holds
Fastchess settings and statistics, `games.pgn` contains annotated games,
and each session has a separate log and `events-*.jsonl` stream.

### Regression: PV continues after threefold repetition

The `pawn-draw` case starts without game history. The
[six-piece tablebase](https://lichess.org/analysis/standard/8/8/8/8/3k2p1/2p3P1/2P1K3/8_w_-_-_0_1)
gives Kf2 as White's only drawing move. Repeating Kf2 Ke4 Ke2 Kd4 twice
reaches threefold in eight plies. Black also has other drawing replies.

The `threefold` case uses [Hamppe–Meitner, Vienna 1872](https://en.wikipedia.org/wiki/Immortal_Draw).
The players agreed to a draw after 18...Bb7+, the second occurrence of
the position after 16...Bb7+. Continuing with 19.Kb5 Ba6+ 20.Kc6 Bb7+
reaches the third occurrence. White's other king moves allow mate and
Black needs the checks to compensate for the material deficit.

Fastchess 1.8.3-alpha flagged this in game 2 of the 2+0.02 smoke match
on 2026-12-18. White was `56395e5`, Black was `e829e1d`. The original
`threefold` case in `git show 0eb0ff6:test/fixtures/tactics.epd` reproduces
it at depth 7 on `56395e5`. Other continuations are playable in that game.

White to move after 40 plies:
`4rrk1/pp1b1pbp/q2p2p1/P2P4/1BRp4/3P2PP/1P3PBK/3Q1R2 w - - 5 21`.
Use the fixture's full history. Starting from this FEN loses the first
occurrence at ply 37.

At depth 7 (seldepth 16, 501,478 nodes, score 0 cp) the engine reported:

```text
pv c4c1 d7f5 c1c4 f5d7 c4c1 d7f5 c1c4
```

The same position occurs at plies 37, 41 and 45. The PV should end after
the fifth ply, `c4c1`. The final `d7f5 c1c4` is the bug. The same line
also reproduces on `8ceae1c` and `e829e1d`. Commit `2525505` fixed
`Search.pv_from_tt` to stop at the third occurrence.

## Compare evaluation or pruning changes

Compare two commits at depth 10 using the [Fastchess setup](#fastchess-matches):

```sh
opam exec -- python3 bin/experiment.py start analysis/experiments/depth-1 \
  --base origin/main --candidate HEAD --preset depth --pairs 100 --seed 126
```

Estimate uncertainty using the 100 opening pairs because the two games
from each position are related. Fixed depth gives a slower evaluation
more time. Confirm promising changes in a new directory with
`--preset ltc --holdout --pairs 500` to give both engines equal clocks.

## Earlier experiments worth remembering

Computing piece counts and slider masks from bitboards, assembling check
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

The original Requin experiments reported regressions from stopping the root
scout loop on the first aspiration fail-high and from depth-one late-move
pruning. History-aware reductions and continuation history also failed to
improve the suite. Revisit them only with a specific hypothesis and a fresh
baseline.

The port's boxed versus unboxed attack-table comparison did not establish a
clear timing win. [`Attack_table.get`](lib/attack_table.ml) boxes the loaded
value. Check generated code and allocation counts before extending that design
to other tables.

On 2026-12-26, these search changes showed no gain. Each was played at
3+0.03 with one thread against a build that already reduced late quiet moves
at the root and at PV nodes. The matches were stopped by hand, before the
SPRT reached a decision, so they do not prove a loss. Retry them once the
NNUE network is final, because their margins depend on the evaluation.

| Change | Games | Elo (95%) | Ptnml(0-2) |
| --- | ---: | ---: | --- |
| Quiescence probes and stores the transposition table | 922 | +7 [-8, +23] | [29, 100, 189, 108, 35] |
| The same, with an interim NNUE network | 1196 | +1 [-13, +15] | [38, 151, 207, 173, 29] |
| Razoring to depth 3, margin 500 + 300 × depth² | 304 | +2 [-28, +33] | [12, 40, 48, 38, 14] |
| ProbCut from depth 5, margin 230 | 1282 | -1 [-15, +14] | [55, 146, 230, 166, 44] |
| Two more plies of reduction at expected cut nodes | 1138 | -2 [-17, +13] | [45, 145, 201, 128, 50] |
| Quiescence skips captures that stay 340 below alpha | 660 | -3 [-22, +17] | [27, 74, 127, 81, 21] |
| Singular extensions from depth 8, margin 4 × depth | 1032 | -4 [-19, +12] | [39, 129, 187, 126, 35] |
| Reduce captures that lose material | 1034 | -13 [-29, +3] | [42, 140, 186, 113, 36] |
| Prune earlier when the evaluation is improving, reduce more when it is not | 152 | -25 [-68, +17] | [10, 16, 30, 15, 5] |

Fourteen games of the cut-node match were lost on time when the machine ran
out of memory.
