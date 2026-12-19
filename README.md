# OxRequin

OxRequin is a standalone OxCaml port of [Requin](https://github.com/jamestjw/requin_ocaml/tree/ffee5e9fb51e44ac4c92076a90e9293875a61825).
It represents positions as immutable board snapshots. Each search owns its
search tables. Rook and bishop attack tables use unboxed `int64_u` arrays.

## Run the Lichess bot with Docker and systemd

On a Linux host with Docker Engine, the Docker Compose plugin, Git, and systemd:

1. Clone this repository.
2. Copy `deploy/config/config.example.yml` to `deploy/config/config.yml`.
3. Copy `deploy/.env.example` to `deploy/.env` and set `LICHESS_BOT_TOKEN` to
   your Lichess bot token.
4. From the repository root, run `sh deploy/install.sh`. The script copies the
   checkout to `/opt/oxrequin`, pulls the prebuilt image, and enables the
   `oxrequin` systemd service to start at boot. It stores matchmaking history
   in `/opt/oxrequin/data`, which survives container restarts. No local image
   build is needed.

To restart the bot and pull the latest image:

```sh
sudo systemctl restart oxrequin
```

To stop and remove the systemd service without deleting the checkout or token:

```sh
sh /opt/oxrequin/deploy/uninstall.sh
```

Check the service with `sudo systemctl status oxrequin`. Follow its logs with
`sudo journalctl -u oxrequin -f`. The token stays in the untracked
`deploy/.env`. Do not commit or share the token.

For an existing installation, add `history_file: /data/matchmaking.json` under
`matchmaking` in `deploy/config/config.yml`. Then pull the latest `main` and run
`sh deploy/install.sh` again. The installer creates
`/opt/oxrequin/data` for persistent matchmaking history.

## Build and run

With opam initialized, create the switch once. Skip `switch create` if you
already have `5.4.0+ox`.

```sh
opam update default
opam switch create 5.4.0+ox --repos ox=git+https://github.com/oxcaml/opam-repository.git,default
opam switch link 5.4.0+ox .
opam install . --deps-only --with-test
opam exec -- dune build --profile release
opam exec -- dune exec --profile release oxrequin
```

Send `uci`, `isready`, `position startpos`, and `go depth 5` on separate
lines. The engine prints a `bestmove` line after searching. Send `quit` to exit.

## Time control

`go` reads `wtime`, `btime`, `winc`, `binc`, `movestogo`, and `movetime`, all in
milliseconds. Without any of them, `go` searches to depth 5. With a clock, it
searches up to depth 64 until the time budget runs out. An explicit `depth N`
still caps the search.

The budget has a soft limit and a hard limit. With `movetime`, both equal
`movetime - overhead`. Otherwise, for the side to move:

- `avail = time - overhead`
- `soft = min(avail / movestogo + 3/4 * inc, avail / 2)`, with `movestogo`
  clamped to 1 to 50 and 30 when absent
- `hard = min(4 * soft, avail / 2)`, but never below `soft`

Each limit is at least 1 ms. After each completed depth, the engine stops if
twice the elapsed time reaches the soft limit, because the next depth usually
costs about as much as all earlier ones together. At the hard limit it aborts
the current depth and plays the best move of the last completed depth. Depth 1
always finishes, so the engine always has a legal move.

`setoption name Move Overhead value N` sets the overhead from 0 to 5000 ms. The
default is 30 ms. It covers network and GUI lag.

## Check correctness

```sh
opam exec -- dune runtest
opam exec -- dune exec --profile release bin/perft.exe -- suite 4
```

## Compare search performance

Run the 22-position suite with the release build:

```sh
opam exec -- dune exec --profile release bin/bench.exe
```

See [Search performance](SEARCH_PERF.md) for experiments and how to compare builds.

For a paired Fastchess match between two committed revisions, install
[Fastchess](https://github.com/Disservin/fastchess/releases/tag/v1.8.3-alpha)
on `PATH` and run:

```sh
opam exec -- python3 bin/experiment.py start analysis/experiments/smoke --base origin/main --candidate HEAD
```

See [Fastchess presets, SPRT, and resumption](SEARCH_PERF.md#fastchess-matches).

Fastchess draws from 1,500 development positions by default. Add
`--preset depth --pairs 100 --seed 126` for 200 depth-10 games.
Use `--holdout --pairs 500` for a separate confirmation run.

### Reading benchmark results

- `depth` is the actual completed depth. `requested_depth` is the configured
  limit. Forced mates can finish before that limit.
- `seldepth` is the deepest ply reached from the root, including quiescence
  search. It counts actual plies, not depth reductions.
- All counters are cumulative for the entire search, including earlier depths
  and failed aspiration-window attempts. `nodes = main_nodes + qnodes` counts
  function entries in main search and quiescence search.
- `aspiration_retries` counts failed root aspiration attempts.
  `aspiration_nodes` is the subset of total nodes spent in those attempts, not
  an additional count.
- Benchmark `time` and `total_time` are CPU seconds for complete searches,
  including setup. NPS divides cumulative nodes by that same interval. Suite
  NPS divides total nodes by total time, not an average of per-position rates.
- Search `info` callbacks also report cumulative counters and CPU time since
  search entry. Do not sum successive callbacks. The last callback contains the
  totals.
- The suite intentionally mixes tactical middlegames, quieter middlegames, endgames, promotions, and in-check positions.
- Search instrumentation reports fail-highs by stage, move-index bucket, and remaining depth.
- On the current suite, most fail-highs come from move index `0`, and mostly from `hash`, `good_caps`, and `killers`.

### Port results

The original Requin release build used OCaml 5.3 with Flambda. OxRequin used
OxCaml 5.4.0-ox9. Five alternating runs on the same Linux x86-64 host produced
the following CPU times for all 22 positions, including search setup.

| Build | Median | Range |
| --- | ---: | ---: |
| Requin `ffee5e9` with Flambda | 2.161 s | 2.152 to 2.233 s |
| OxRequin | 0.252 s | 0.250 to 0.254 s |

Both builds searched 676,278 nodes and returned the same moves, scores, and
depths. The 8.58x speedup measures the whole port, including compiler changes.
The original profile spent much of its time shifting bits to find square
indices and looking up tree maps. The port uses trailing-zero counts and
fixed-size board lookups. In the new profile, piece evaluation, transposition
table probes, and making moves account for much of the remaining CPU time.

### Rule-50 hashing benchmarks

```sh
# Search 16 endgame cases at depth 8, with halfmove clocks 14, 22, 54, and 94.
opam exec -- dune exec --profile=release bin/bench.exe -- rule50
```

For search comparisons, build/copy a baseline executable before changing the mixer,
then run both executables with `rule50` several times, alternating run order.
Compare cumulative nodes, completed depth, best move/score, and median CPU time.
The output includes the parsed starting `rule50` clock so it can be checked.
Small searches may not put enough pressure on the TT to show a speed or node-count
gain; improved hash distribution alone is not evidence of an Elo improvement.
