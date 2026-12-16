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

[`populate_capture_buckets`](lib/search.ml) sorts both capture lists before
searching any good capture. Keep the bad captures in their original bucket
order until `Stage_bad_captures`. Sort them only if the picker reaches that
stage. Preserve the current order for equal scores.

Count how many nonempty bad-capture buckets the search builds and how many it
consumes. If most go unused, check whether deferring the sort reduces CPU time
and allocation across the suite.

### 2. Generate quiet moves directly

[`generated_quiet_moves`](lib/search.ml) generates all legal moves and filters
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

[`ordered_moves_by_score`](lib/search.ml) allocates scored pairs and lists.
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
for run in 1 2 3 4 5; do
  "$baseline/bench.exe" > "$baseline/before-$run.txt" || break
  _build/default/bin/bench.exe > "$baseline/after-$run.txt" || break
  grep '^total nodes=' "$baseline/before-$run.txt" "$baseline/after-$run.txt"
done
```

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

## Earlier experiments worth remembering

The original Requin experiments reported regressions from stopping the root
scout loop on the first aspiration fail-high and from depth-one late-move
pruning. History-aware reductions and continuation history also failed to
improve the suite. Revisit them only with a specific hypothesis and a fresh
baseline.

The port's boxed versus unboxed attack-table comparison did not establish a
clear timing win. [`Attack_table.get`](lib/attack_table.ml) boxes the loaded
value. Check generated code and allocation counts before extending that design
to other tables.
