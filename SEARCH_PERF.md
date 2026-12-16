# OxRequin search performance

Start with the move picker. It sorts moves that a cutoff can prevent the
engine from ever searching. Try one change at a time and keep the position
API functional. Use the [benchmark instructions](README.md#compare-search-performance)
to compare against the current OxRequin build.

The port's Linux x86-64 CPU profile identified piece evaluation, transposition
table probes, garbage collection, move execution, and attack generation as
expensive paths. The order below favors small experiments that are easy to
verify. It does not predict speedups.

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

The script runs six pairs and swaps the order after each pair. It writes raw
output to a new directory and stops if any position's result or node count
changes. Use it for changes that preserve the search tree.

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

## Compare evaluation or pruning changes

Before changing a parameter, save a baseline UCI engine:

```sh
baseline=$(mktemp -d)
opam exec -- dune build --profile release bin/main.exe
cp _build/default/bin/main.exe "$baseline/main.exe"
```

After the change, build the candidate with the same compiler and profile.
Run both engines with Python 3.10 or later and the `chess` package:

```sh
opam exec -- dune build --profile release bin/main.exe
python3 -m venv "$baseline/venv"
"$baseline/venv/bin/pip" install chess==1.11.2
"$baseline/venv/bin/python" bin/selfplay.py "$baseline/main.exe" _build/default/bin/main.exe --depth 8 > games.jsonl
tail -1 games.jsonl
```

The candidate plays both colors in each of [24 openings](bin/openings.txt).
The default and minimum depth is 8. Only a mate score can end a search
early. Each game records its moves, completed depths, and candidate score.
The runner claims available draws and stops with an error if a game
has no result after 300 plies.
Use this as a quick check. Fixed depth gives a slower evaluation more time.
Confirm promising changes with fresh openings and equal clocks before
drawing conclusions about strength.

## Earlier experiments worth remembering

Against `simplify-engine` at `e2c9cd5`, computing piece counts and slider
masks from bitboards, assembling check information once per move, and
inlining the per-piece evaluation loop reduced median search CPU time.
Six pairs of release runs on one Linux x86-64 core gave these results:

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
