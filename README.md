# OxRequin

OxRequin is a UCI chess engine written in OxCaml. It ports
[Requin](https://github.com/jamestjw/requin_ocaml/tree/ffee5e9fb51e44ac4c92076a90e9293875a61825)
to a standalone executable.

[Run the Lichess bot](#run-the-lichess-bot) with Docker, or
[build the engine locally](#build-the-engine-locally) to use it with a chess GUI.
The [UCI reference](UCI.md) covers time controls and Syzygy tablebases.
[Trace a search](SEARCH_FLOW.md) from `go` through one depth to `bestmove`.

## Run the Lichess bot

Use a Linux host with Git, Docker Engine, the Docker Compose plugin, systemd,
and `sudo`. Have your Lichess bot token ready.

1. Clone the repository and copy the sample configuration.

   ```sh
   git clone https://github.com/jamestjw/oxrequin.git
   cd oxrequin
   cp deploy/config/config.example.yml deploy/config/config.yml
   cp deploy/.env.example deploy/.env
   ```

2. Set `LICHESS_BOT_TOKEN` in `deploy/.env`. Keep the token private.
3. Run the installer as your regular user. The installer uses `sudo` to copy
   the checkout to `/opt/oxrequin`, pull the image, and start the service.

   ```sh
   sh deploy/install.sh
   ```

4. Check that the service is active and the bot connects to Lichess.

   ```sh
   sudo systemctl status oxrequin
   sudo journalctl -u oxrequin -f
   ```

The service starts at boot. Matchmaking history persists in `/opt/oxrequin/data`.

The Docker image ships the [October NNUE network](networks/oxrequin.nnue)
and loads it by default, including for existing configurations that omit
`EvalFile`. The [sample configuration](deploy/config/config.example.yml)
selects `/app/networks/oxrequin.nnue` explicitly. To use classical evaluation,
set `EvalFile: "<empty>"` under `engine.uci_options` and restart the bot.
See [evaluation options](UCI.md#evaluation) and [match results](training/interpolation.md).

The sample configuration requests four [search workers](UCI.md#parallel-search)
and lets the engine manage the game clock. Remove `engine.go_commands.depth`
from a previous configuration to lift its depth cap. The engine now honors
`engine.uci_options.Threads`.

### Opening books

The [sample configuration](deploy/config/config.example.yml) uses the first
book with a matching move. `book-overrides.bin` plays `5...O-O` after
`1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 4.O-O Nf6 5.Re1` to avoid the knight shuffle.
Other positions fall through to Perfect2023, then to the engine.

For an existing installation, put `/app/books/book-overrides.bin` first in
`engine.polyglot.books` in `/opt/oxrequin/deploy/config/config.yml`. If the
`polyglot` section is missing, copy it from the sample under `engine`.
Restart the service with the updated image to load the books.

### Update or remove the bot

To pull the latest image and restart the bot, run:

```sh
sudo systemctl restart oxrequin
```

If an older installation loses matchmaking history on restart, update your
original checkout with `git pull --ff-only origin main`. Add
`history_file: /data/matchmaking.json` under `matchmaking` in
`deploy/config/config.yml`. Run `sh deploy/install.sh` again.

To remove the service and keep the checkout, token, and history, run:

```sh
sh /opt/oxrequin/deploy/uninstall.sh
```

## Build the engine locally

Run these commands from the repository root after you initialize opam.

1. If you do not have the `5.4.0+ox` switch, create it.

   ```sh
   opam update default
   opam switch create 5.4.0+ox --repos ox=git+https://github.com/oxcaml/opam-repository.git,default
   ```

2. Link the switch to the checkout and build the engine.

   ```sh
   opam switch link 5.4.0+ox .
   opam install . --deps-only --with-test
   opam exec -- dune build --profile release
   ```

3. Test the engine from the starting position.

   ```sh
   printf 'uci\nisready\nposition startpos\ngo depth 5\nquit\n' |
       _build/default/bin/main.exe --eval-file networks/oxrequin.nnue
   ```

Look for `id name requin NNUE` followed by the network fingerprint, `uciok`,
`readyok`, and a line that starts with `bestmove`. In your chess GUI, select
`_build/default/bin/main.exe` and set `EvalFile` to the absolute path of
`networks/oxrequin.nnue`. A local engine with no network configured starts
with classical evaluation.

## Use Syzygy tablebases

The Docker image includes Fathom and the three-, four-, and five-piece
win, draw, and loss (WDL) tables. The engine loads them from `/app/syzygy`
at startup. You can use the bundled tables offline.

### Check the Docker image

Run a promotion search without a network connection or a bot token.
Replace the image name if you built the image locally.

```sh
printf 'position fen 7k/P7/8/8/8/8/8/4K3 w - - 0 1\ngo depth 1\nquit\n' |
	docker run --rm -i --network none --entrypoint /app/engines/requin ghcr.io/jamestjw/oxrequin:latest
```

Look for `tbhits` followed by a positive number in the `info` line.
The engine omits `tbhits` when no probe succeeds.

To add six-piece tables, mount their directory at `/extra` with read-only
access. Set `OXREQUIN_SYZYGY_PATH=/app/syzygy:/extra` in `deploy/.env`.

### Enable Syzygy in a local build

The default local build skips Fathom. To enable probes on Linux:

1. Build [Fathom](https://github.com/jdart1/Fathom) and download the
   [WDL files](https://tablebase.lichess.ovh/tables/standard/3-4-5-wdl/).
2. If Fathom is outside the system search paths, set `C_INCLUDE_PATH` to the
   directory with `tbprobe.h` and `tbconfig.h`. Set `LIBRARY_PATH` to the
   directory with `libfathom`. For a shared library, add that directory to
   `LD_LIBRARY_PATH` too.
3. Build the engine and start it with the directory that contains your `.rtbw` files.

   ```sh
   OXREQUIN_FATHOM=1 opam exec -- dune build --profile release
   OXREQUIN_SYZYGY_PATH=/path/to/tables _build/default/bin/main.exe
   ```

To change the directory or disable probes during a session, use
[`SyzygyPath`](UCI.md#syzygypath).

## Check correctness

Run the test suite and check legal move counts through depth 4.

```sh
opam exec -- dune runtest
opam exec -- dune exec --profile release bin/perft.exe -- suite 4
```

## Compare search performance

Run the [search benchmark](SEARCH_PERF.md#benchmark-output-and-port-results)
with the release build.

```sh
opam exec -- dune exec --profile release bin/bench.exe
```

To compare two commits, install [Fastchess](https://github.com/Disservin/fastchess/releases/tag/v1.8.3-alpha)
on `PATH`. Choose a new output directory for each match.

```sh
git fetch origin main
opam exec -- python3 bin/experiment.py start analysis/experiments/smoke \
	--base origin/main --candidate HEAD --preset smoke --pairs 4
```

The match excludes uncommitted changes. See [Fastchess matches](SEARCH_PERF.md#fastchess-matches)
for longer runs, holdout positions, and how to resume a match.
