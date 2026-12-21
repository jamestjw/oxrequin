# OxRequin

OxRequin is a standalone OxCaml port of [Requin](https://github.com/jamestjw/requin_ocaml/tree/ffee5e9fb51e44ac4c92076a90e9293875a61825).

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

## Optional Syzygy tablebases

The Docker image links Fathom statically and loads all 145 three- through
five-piece WDL tables from `/app/syzygy` at startup. The build downloads
about 378 MiB from [Lichess](https://tablebase.lichess.ovh/tables/standard/3-4-5-wdl/)
and verifies each file against `deploy/syzygy.sha256`. No runtime download or
bot configuration change is needed. The engine only uses WDL tables.

To add six-piece WDL tables, mount them read-only at `/extra` and set
`OXREQUIN_SYZYGY_PATH=/app/syzygy:/extra`. The `SyzygyPath` UCI option
overrides this startup default.

The default local build needs no tablebase library. To enable Syzygy, make
[Fathom](https://github.com/jdart1/Fathom)'s headers and `libfathom` available
to the C compiler and linker, then build with:

```sh
OXREQUIN_FATHOM=1 opam exec -- dune build --profile release
```

If Fathom is outside your system search paths, set `C_INCLUDE_PATH` to the
directory with `tbprobe.h` and `tbconfig.h` and `LIBRARY_PATH` to the library
directory. For a shared library, make it available to the loader as well
(`LD_LIBRARY_PATH` on Linux).

Send `setoption name SyzygyPath value /path/to/tables` to load `.rtbw` files.
Use a colon to separate directories on Unix. Send
`setoption name SyzygyPath value <empty>` to disable probes. The engine searches
normally when no matching table is available. `tbhits` in UCI search output
counts successful probes.

The engine probes interior search positions only when the halfmove clock is
zero and there are no castling rights. Cursed wins and blessed losses count as
draws under the fifty-move rule. Wins and losses use a non-mate score. The
engine still searches for a move. It does not probe distance to zero, rank
root moves with tablebases, or guarantee progress in won endings.

Fathom is [MIT-licensed](https://github.com/jdart1/Fathom/blob/master/LICENSE)
and is compatible with this project's GPL-3.0-only license. The repository
does not bundle Fathom or tablebase files.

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

See [benchmark output and port results](SEARCH_PERF.md#benchmark-output-and-port-results)
for benchmark field definitions, historical port measurements, and Rule-50
hashing instructions.
