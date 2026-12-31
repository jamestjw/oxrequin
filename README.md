# OxRequin

OxRequin is a chess engine written in [OxCaml](https://oxcaml.org/). It uses the
Universal Chess Interface (UCI) to communicate with chess GUIs and bots.

The Docker image includes the [Test80 neural network](training/test80.md) for
position evaluation and [Syzygy tablebases](UCI.md#docker-image-contents) for
endgames. Both work offline after you pull the image.

## Run the engine with Docker

Search the starting position to a depth of five plies:

```sh
printf 'uci\nisready\nposition startpos\ngo depth 5\nquit\n' |
	docker run --pull=always --rm -i ghcr.io/jamestjw/oxrequin:latest
```

Look for `uciok`, `readyok`, and a final `bestmove` line. To send your own
UCI commands, run `docker run --rm -i ghcr.io/jamestjw/oxrequin:latest`.
Enter `quit` to exit.

## Build the engine locally

Initialize [opam](https://opam.ocaml.org/doc/Install.html), then run these
commands from the repository root.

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

## Connect a chess GUI or bot

In a UCI-compatible GUI, select `_build/default/bin/main.exe` as the engine.
Set `EvalFile` to the absolute path of `networks/oxrequin.nnue` to use Test80.
Local builds default to classical evaluation. To enable endgame probes,
[build with Fathom](UCI.md#enable-syzygy-in-a-local-build).

For Lichess, use [golichess](https://github.com/jamestjw/golichess) to manage
the bot account and opening books. See the [bot setup notes](deploy/MIGRATING.md)
for Test80 paths and instructions for replacing the old systemd service.

## Documentation

| Topic | Guide |
| --- | --- |
| Engine settings | [UCI options, time controls, and tablebases](UCI.md) |
| Search | [How the engine chooses a move](SEARCH_FLOW.md) |
| Evaluation | [NNUE architecture](training/architecture.md) and [training instructions](training/README.md) |
| Development | [Tests and releases](CONTRIBUTING.md), [benchmarks and matches](SEARCH_PERF.md), and [experiment results](EXPERIMENTS.md) |

## Credits and license

OxRequin is a port of [Requin](https://github.com/jamestjw/requin_ocaml/tree/ffee5e9fb51e44ac4c92076a90e9293875a61825)
licensed under [GPL-3.0-only](https://www.gnu.org/licenses/gpl-3.0.html).
See the [training data notice](networks/NOTICE.md) for the bundled network.
