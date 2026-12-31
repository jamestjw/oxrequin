# Measure search speed and playing strength

Check the [experiment log](EXPERIMENTS.md) and open pull requests for earlier attempts.
Test one change at a time. For speed work, take a fresh CPU profile first.

| Question | Check |
| --- | --- |
| Does the same search run faster? | [Compare release builds](#compare-release-builds) |
| Does the engine still find the right moves? | [Run the tactical suite](#tactical-regression-suite) |
| Does the engine play better? | [Play paired games](#fastchess-matches) |
| Can I run all the checks on two commits? | [Run a complete experiment](#run-a-complete-experiment) |

## Compare release builds

Use the [local build environment](README.md#build-the-engine-locally) and
[uv](https://docs.astral.sh/uv/). Run these commands from the repository root.
Save the baseline before you edit the engine.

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
uv run bin/compare_bench.py "$baseline/bench.exe" _build/default/bin/bench.exe "$baseline/main"
uv run bin/compare_bench.py "$baseline/bench.exe" _build/default/bin/bench.exe "$baseline/rule50" --rule50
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
- For pruning or move-order changes, node counts can differ.
  Compare time to the same depth and check tactical results. Use controlled
  games to assess playing strength. Nodes per second (NPS) alone cannot
  establish an Elo gain.

## Read the benchmark output

The [benchmark suite](bin/bench.ml) covers middlegames, endgames, promotions,
and positions where a side is in check. Run it with classical evaluation or Test80:

```sh
opam exec -- dune exec --profile release bin/bench.exe
opam exec -- dune exec --profile release bin/bench.exe -- --eval-file networks/oxrequin.nnue
```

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
opam exec -- uv run bin/tactics.py analysis/experiments/tactics-1 \
  --base origin/main --candidate HEAD --suite all --depth 7
```

Use a fresh directory. The default suite has 14 [EPD positions](test/fixtures/tactics.epd),
including a game that reaches threefold repetition. It includes the seven inline mating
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

Install [Fastchess](#fastchess-matches) first. Commit the candidate and choose
a new output directory. The launcher excludes uncommitted changes.

```sh
opam exec -- uv run bin/experiment.py run analysis/experiments/run-1 \
  --base origin/main --candidate HEAD --depth 7 --repeats 3 --preset smoke --pairs 4
uv run bin/experiment.py history analysis/experiments
```

`run` uses the Fastchess requirements and options below, including optional
`--sprt`, and accepts the same tactical limits and suite as `tactics.py`.
It runs candidate Dune tests and depth-4 perft, alternates release benchmarks
(three samples per revision by default), then compares tactics and starts the
match with the same release engines. Failed checks and inconsistent benchmark
results within a revision stop the run. The launcher reports differences
between revisions and tactical regressions, then continues with the match.

`report.json` combines the checks, benchmark samples, tactical summary and
candidate match statistics. `history` reads these reports in creation order.
Use `resume` below for an interrupted match. The earlier stages are preserved.
Inspect the session log for the decision of the sequential probability ratio
test (SPRT). Compare runs with the same suite, limits, and machine.

## Fastchess matches

On Linux or macOS, use [uv](https://docs.astral.sh/uv/), Git, tar, the project's opam switch and
[Fastchess v1.8.3-alpha](https://github.com/Disservin/fastchess/releases/tag/v1.8.3-alpha).
Put the binary on `PATH` or pass `--fastchess /absolute/path/to/fastchess`
on both `start` and `resume`. Run from the repository root. Only use trusted
revisions and match directories: builds and Fastchess configurations run code.

```sh
git fetch origin main
opam exec -- uv run bin/experiment.py start analysis/experiments/check-1 \
  --base origin/main --candidate HEAD --preset smoke --pairs 4 --jobs 2
```

Choose a new directory per run. The launcher resolves the two commits before
building either one, extracts each into a temporary directory and builds
`bin/main.exe` with the same release toolchain. Uncommitted engine changes
are excluded. The candidate is always the first engine in the results.

To test the bundled network against classical evaluation, add
`--candidate-net networks/oxrequin.nnue` to `run` or `start`.
The launcher ignores `OXREQUIN_EVAL_FILE` so the baseline stays classical.
The launcher copies the network into the run directory, records its SHA-256
checksum, and checks both UCI engine names.
Only the candidate receives `--eval-file`, including during benchmarks and
tactical tests. The network's BLAKE2b-256 fingerprint appears in
`candidate.uci` and the game headers.
`resume` checks the saved model and both engine identities again. A network
change requires a new run directory.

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
each ECO group from A to E, taken after eight moves from Stockfish's
[8moves_v3.pgn](https://github.com/official-stockfish/books/blob/37751b08db745aa02babfa74056dd1168b9da803/8moves_v3.pgn.zip)
([CC0](https://github.com/official-stockfish/books/blob/37751b08db745aa02babfa74056dd1168b9da803/LICENSE)).
Each consecutive block of five contains one opening from each group before
Fastchess shuffles the book. Stockfish 18 scored each start within ±60 cp
at depth 10. Each start has a unique pawn structure. Its legal continuations
through two plies share no position with those of any other opening in
the book. Later transpositions remain possible.

### Score opening pairs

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
opam exec -- uv run bin/experiment.py start analysis/experiments/search-1 \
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
uv run bin/experiment.py resume analysis/experiments/search-1
```

Keep the directory intact. The launcher checks the Fastchess executable,
saved engines, book, manifest and checkpointed match files before resuming.
There is no automatic recovery after a hard kill. `manifest.json` records
revisions, tool versions, checksums and match arguments. `match.json` holds
Fastchess settings and statistics, `games.pgn` contains annotated games,
and each session has a separate log and `events-*.jsonl` stream.

## Compare evaluation or pruning changes

Compare two commits at depth 10 using the [Fastchess setup](#fastchess-matches):

```sh
opam exec -- uv run bin/experiment.py start analysis/experiments/depth-1 \
  --base origin/main --candidate HEAD --preset depth --pairs 100 --seed 126
```

Estimate uncertainty using the 100 opening pairs because the two games
from each position are related. Fixed depth gives a slower evaluation
more time. Confirm promising changes in a new directory with
`--preset ltc --holdout --pairs 500` to give both engines equal clocks.
