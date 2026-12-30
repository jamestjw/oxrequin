# OxRequin NNUE training and strength tests

The Docker image loads the [Test80 network with 512 hidden units](../networks/oxrequin.nnue) by default.
For a local build, [set `EvalFile`](../UCI.md#evaluation).
The [architecture diagrams](architecture.md) show how the engine selects one of 27 outputs based on the number of pieces.

Test80 learned from games that Leela Chess Zero played against itself. December and the
older networks learned from human games. Test80 scored 79.50% in a
[400-game match against December](test80.md#match-results) at `10+0.1` on `v0.1.35`.
To train it yourself, follow [Reproduce the Test80 networks](reproduce-test80.md).

December scored 64.10% in a [592-game match against October](december.md#match-results)
at `5+0.05` on `ea2ac0d`. In separate matches on `v0.1.27`, December beat November
and November beat [October](interpolation.md) at both `5+0.05` and `30+0.3`.

[Doubling the hidden layer to 256 units](december.md#testing-256-hidden-units)
reduced prediction loss by 5.55% on the December test set. Its playing strength
is still unmeasured.

## Pilot

This experiment asks whether a small integer network predicts Stockfish 19 scores more accurately than OxRequin's classical evaluator. It runs outside search. A win here qualifies the network for integration and timed matches.

See the [second generation](generation-two.md) for the larger sample, CUDA training, SCReLU exports and comparisons against the longer-trained pilot.

The [phase experiment](phase-experiment.md) compares one and eight outputs on two sample sizes. The [file reflection experiment](file-reflection.md) tests horizontal reflection during training, a longer schedule and a blend with classical evaluation.

## Prepare the inputs

Run the commands from the repository root on Linux x86-64. Use the project's OxCaml switch and Python 3.12. The CPU build of PyTorch suffices for this network. Choose a new output directory for each run.

```sh
run=analysis/nnue
mkdir -p "$run"
uv venv --python 3.12 "$run/env"
py="$run/env/bin/python"
uv pip install --python "$py" -r training/requirements.txt
opam exec --switch=5.4.0+ox -- dune build --profile release bin/eval_positions.exe
```

Download the [official Linux release](https://github.com/official-stockfish/Stockfish/releases/tag/sf_19) and the [January 2013 rated standard games](https://database.lichess.org/) under CC0. Check both files before extraction. The release contains its own network. Export it to pin the exact weights used for labeling.

```sh
archive=lichess_db_standard_rated_2013-01.pgn.zst
sf="$run/stockfish/stockfish-linux-x86-64-universal"
curl -fL "https://database.lichess.org/standard/$archive" -o "$run/$archive"
curl -fL https://github.com/official-stockfish/Stockfish/releases/download/sf_19/stockfish-linux-x86-64-universal.tar.gz -o "$run/sf19.tar.gz"
sha256sum -c <<EOF
aa40b3671fa3cf1072eb182892cd90b0e1e003a4a5943492f64b77e7f3fd1635  $run/$archive
9defc0d4e55d49c65a6d042f3e571a39fcea499ade6dbe741b53b8c65e03611f  $run/sf19.tar.gz
EOF
tar xzf "$run/sf19.tar.gz" -C "$run"
"$sf" "export_net $run/teacher.nnue"
sha256sum -c <<EOF
1a298aa575a085434d29027978dc36867fe9c5bcea9376654b7a8eba1e52dfc2  $run/teacher.nnue
EOF
```

## Label positions

```sh
"$py" -B -m unittest discover -s training
uvx pyright@1.1.414 -p training --pythonpath "$py"
"$py" training/label.py "$run/$archive" "$run/pilot.jsonl" \
    --teacher "$sf" --net "$run/teacher.nnue" --jobs 10 --count 100000 --nodes 5000 --seed 126
```

Each worker runs a single Stockfish thread with a 4 MiB hash and a new game for each FEN. Use fewer jobs to reduce CPU use. Read `pilot.manifest.json` for the file hashes and split counts. Only use a dataset after the command finishes and writes its manifest.

The sampler walks the archive in order. It picks up to eight random plies per game after the first eight moves by each player. It skips checks, terminal positions, boards with five or fewer pieces, and positions where the teacher chooses a capture or promotion. Mate scores and bounds are ineligible. This favors quiet positions in human games. It does not represent all nodes that search evaluates.

The game ID determines the split, with probabilities of 80% for training and 10% each for validation and testing. The sampler drops duplicate network inputs across all splits. It also excludes the opening book and tactical suite. It compares the piece placement relative to the side to move, since the network cannot see castling rights, en passant rights, or clocks.

Each JSON line contains `game`, `split`, `fen`, `cp`, `bestmove`, `nodes`, `depth`, and `classical_cp`. Both scores favor the side to move when positive. `bin/eval_positions.exe` reads one FEN per line and converts White's score at 208 internal units per pawn to side-to-move centipawns.

## Train and compare

```sh
"$py" training/train.py "$run/pilot.jsonl" "$run/model" --seed 126
"$py" training/report.py "$run/pilot.jsonl" "$run/model/model.nnue" > "$run/report.json"
```

Freeze the network using validation data before reading test results. The report compares mean squared error after applying `sigmoid(cp / 200)` to each score. It resamples whole games 5,000 times. Each draw keeps the paired classical and integer errors for every position in that game.

As a control, the report fits one multiplier to classical scores on training games only. It minimizes the same loss over 0.1 through 4.0 in steps of 0.025. Compare against `calibrated` to check how much a change of scale alone explains. The `teacher within 100 cp` group selects on the target. It favors predictions near zero. Treat all subgroups as exploratory. Their intervals do not correct for multiple comparisons.

Require the upper limit of the 95% interval for integer error minus classical error to be below zero on the held-out test games. If it fails, leave search unchanged. Use fresh test games for a later decision after tuning. Keep the model, manifest, and report together.

## Pilot result

The commands above produced 80,200 training positions and 9,739 validation positions. The held-out test covered 10,061 positions in 3,187 games. Seed 126 selected epoch 28. Repeating the run on the same CPU produced identical model bytes.

| Test set | Classical | Classical times 1.575 | Integer NNUE |
| --- | ---: | ---: | ---: |
| All positions | 0.022183 | 0.018514 | 0.019090 |
| 6 to 12 pieces | 0.014095 | 0.012781 | 0.017037 |
| 13 to 24 pieces | 0.019834 | 0.016087 | 0.016965 |
| 25 to 32 pieces | 0.027467 | 0.023273 | 0.022465 |

Lower loss is better. The paired 95% interval for NNUE minus classical was `[-0.003873, -0.002273]`. Against the calibrated classical score it was `[-0.000226, 0.001388]`. The pilot passed the original comparison. It showed no clear advantage over calibration. The network also had higher loss with 6 to 12 pieces. This comparison measures agreement with Stockfish. It cannot establish an Elo gain.

Integer validation losses were 0.020133, 0.020291, and 0.021098 for seeds 126, 127, and 128. All exceeded the calibrated loss of 0.019136. The extra seeds checked sensitivity to initialization. Only the original seed entered the test comparison.

The reference run used Python 3.12.11 with the pinned packages. Check these SHA-256 digests when reproducing the pilot on the same platform.

```text
608c9ff53a1edae9ad048ef9c98f2d0fe33548518fb0e727681e5b47e0f628fc  pilot.jsonl
f7fd274f5c10ce457d579823b984653d4d08f98c0e46759706a55c2e87b66e31  model/model.nnue
```

## Read the network

See the [`.nnue` binary format](binary-format.md) for the versions the engine loads. This section describes the original `OXNNUE01` pilot.

The trainer uses a shared 768 by 128 linear layer. Half of its units start with material values plus small random perturbations. All weights remain trainable. The trainer runs AdamW for 30 epochs by default and exports the checkpoint with the lowest float validation loss. `training.json` records the learning curve and run details. `examples.json` gives validation FENs and exact integer scores for the exported model.

`OXNNUE01` is specific to OxRequin. Read all fields in little-endian order.

| Field | Encoding |
| --- | --- |
| Header | Eight ASCII bytes `OXNNUE01`, then five unsigned 32-bit integers `768, 128, 8192, 4096, 200` |
| Input weights | 768 rows of 128 signed 16-bit integers |
| Hidden bias | 128 signed 16-bit integers |
| Output weights | 256 signed 16-bit integers, side to move first |
| Output bias | One signed 32-bit integer |

Index a piece as `64 * piece + square`. Number squares from a1 to h8. Number White pawn through king from 0 to 5 and Black pawn through king from 6 to 11. For Black's perspective swap colors and flip ranks. Add the active rows to the bias in signed 32-bit arithmetic for each perspective. Clip each sum to `[0, 8192]` before taking the output dot product.

Add the output bias to the dot product in signed 64-bit arithmetic. Multiply by 200 and divide by `8192 * 4096`. Round to the nearest centipawn with ties away from zero. Export rounds weights to nearest with ties to even. `network.py` implements the integer reference without PyTorch.
