# OxRequin

OxRequin is a UCI chess engine written in OxCaml. It ports
[Requin](https://github.com/jamestjw/requin_ocaml/tree/ffee5e9fb51e44ac4c92076a90e9293875a61825)
to a standalone executable.

[Run the engine with Docker](#run-the-engine-with-docker), or
[build it locally](#build-the-engine-locally) to use it with a chess GUI.
To play on Lichess, [connect it to golichess](#play-on-lichess).
The [UCI reference](UCI.md) covers time controls and Syzygy tablebases.
[Trace a search](SEARCH_FLOW.md) from `go` through one depth to `bestmove`.

## Run the engine with Docker

The image `ghcr.io/jamestjw/oxrequin` starts the engine and speaks UCI on
standard input and output.

```sh
printf 'uci\nisready\nposition startpos\ngo depth 5\nquit\n' |
	docker run --rm -i ghcr.io/jamestjw/oxrequin:latest
```

The image has these files under `/app`:

| Path | Contents |
| --- | --- |
| `engines/requin` | The engine binary. |
| `networks/` | The [Test80 NNUE network](networks/oxrequin.nnue) and the [notice for its training data](networks/NOTICE.md). |
| `syzygy/` | The [Syzygy tablebases](#use-syzygy-tablebases). |
| `books/` | The [opening books](#opening-books). |

The engine loads the network by default. To use classical evaluation, set the
UCI option `EvalFile` to `<empty>`. See [evaluation options](UCI.md#evaluation)
and [match results](training/test80.md#match-results).

If you copy these files out of the image, set the UCI options `EvalFile` and
`SyzygyPath` to their new paths. The image sets both defaults with environment
variables, which a copy does not include.

## Play on Lichess

[golichess](https://github.com/jamestjw/golichess) connects the engine to a
Lichess BOT account. Its README explains how to run a bot.

If you installed the bot with `deploy/install.sh`, [move it to
golichess](deploy/MIGRATING.md). Later OxRequin images don't contain the bot.

### Opening books

The engine does not read opening books. golichess reads them through its
`engine.polyglot.books` setting and uses the first book with a matching move.
List `book-overrides.bin` before `perfect2023/Perfect2023.bin`.

`book-overrides.bin` plays `5...O-O` after
`1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 4.O-O Nf6 5.Re1` to avoid the knight shuffle.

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
win, draw, and loss (WDL) tables. It also has distance-to-zero (DTZ) tables for
[some endings](UCI.md#docker-image-contents). The engine loads all of them from
`/app/syzygy` at startup. You can use the bundled tables offline.

### Check the Docker image

Run a promotion search without a network connection.
Replace the image name if you built the image locally.

```sh
printf 'position fen 7k/P7/8/8/8/8/8/4K3 w - - 0 1\ngo depth 1\nquit\n' |
	docker run --rm -i --network none ghcr.io/jamestjw/oxrequin:latest
```

Look for `tbhits` followed by a positive number in the `info` line.
The engine omits `tbhits` when no probe succeeds.

To add six-piece tables, mount their directory at `/extra` with read-only
access and set the environment variable `OXREQUIN_SYZYGY_PATH=/app/syzygy:/extra`.

### Enable Syzygy in a local build

The default local build skips Fathom. To enable probes on Linux:

1. Build [Fathom](https://github.com/jdart1/Fathom) and download the
   [WDL files](https://tablebase.lichess.ovh/tables/standard/3-4-5-wdl/).
2. If Fathom is outside the system search paths, set `C_INCLUDE_PATH` to the
   directory with `tbprobe.h` and `tbconfig.h`. Set `LIBRARY_PATH` to the
   directory with `libfathom`. For a shared library, add that directory to
   `LD_LIBRARY_PATH` too.
3. Build the engine and start it with the directory that contains your table files.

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

Check the types of the Python code and run its tests in the
[training environment](training/README.md#prepare-the-tools-and-the-data). Here `$py` is its Python:

```sh
uvx pyright@1.1.414 --pythonpath "$py"
PYTHONPATH=bin "$py" -B -m unittest discover -s test
"$py" -B -m unittest discover -s training
```

Read each outside format, such as JSON, command-line options, or engine output, into a typed
model in one place. Don't pass `Any` or a raw dictionary further into the code.

## Compare search performance

Run the [search benchmark](SEARCH_PERF.md#read-the-benchmark-output)
with the release build.

```sh
opam exec -- dune exec --profile release bin/bench.exe
```

To compare two commits, install [Fastchess](https://github.com/Disservin/fastchess/releases/tag/v1.8.3-alpha)
on `PATH`. Choose a new output directory for each match.

```sh
git fetch origin main
opam exec -- uv run bin/experiment.py start analysis/experiments/smoke \
	--base origin/main --candidate HEAD --preset smoke --pairs 4
```

The match excludes uncommitted changes. See [Fastchess matches](SEARCH_PERF.md#fastchess-matches)
for longer runs, holdout positions, and how to resume a match.

## Release a new version

Push a version tag that is greater than every earlier one:

```sh
git tag v1.2.3
git push origin v1.2.3
```

GitHub Actions builds the Docker image for amd64 and arm64, and then publishes
it as `1.2.3` and `latest`. The workflow fails without publishing if the tag
doesn't have the form `v1.2.3`, isn't greater than the other tags, or already
has an image.

A released engine reports its version in the UCI name, such as
`id name requin v1.2.3`. Other builds report `id name requin`.
