# Train an OxRequin network

Use the Python trainer to export Test80 networks with 128, 256, or 512 hidden units.
The Docker image includes the 512-unit network. The published results for the
smaller networks came from a separate Bullet training run.

- [Test80 results](test80.md): the data, the settings, and the matches
- [Architecture](architecture.md): how the engine turns a position into a score
- [Binary format](binary-format.md): the bytes of a `.nnue` file
- [Networks before Test80](../EXPERIMENTS.md#networks-before-test80): what we learned from the
  older networks

## Requirements

Use Linux, an NVIDIA GPU, Python 3.12, `uv`, and the [OxCaml switch](../README.md#build-the-engine-locally).
The data file takes 11 GB. You also need the December validation and test
samples described [below](#train-and-export). Check that you have them before
you download the data. Run all commands in one shell from the repository root.

For [CPU tests](../CONTRIBUTING.md#check-the-python-tools), skip the training setup.

## Prepare the tools and the data

Install the Python packages, build the evaluator, and download the data. Use a new output
directory.

```sh
set -eu
run=analysis/test80
mkdir -p "$run/data"
uv venv --python 3.12 "$run/env"
py="$run/env/bin/python"
uv pip install --python "$py" --extra-index-url https://download.pytorch.org/whl/cu128 \
    --index-strategy unsafe-best-match torch==2.8.0+cu128 \
    chess==1.11.2 numba==0.68.1 numpy==2.2.6 pydantic==2.12.5
env -i HOME="$HOME" PATH="$PATH" opam exec --switch=5.4.0+ox -- \
    dune build --profile release bin/eval_positions.exe
git show v0.1.35:networks/oxrequin.nnue > "$run/december.nnue"

file=test80-2022-08-aug-16tb7p.v6-dd.min.binpack
data="$run/data/$file"
revision=1e095a758c630bc58d0b6dac4da44fcd38ac89c2
curl -fL "https://huggingface.co/datasets/official-stockfish/master-binpacks/resolve/$revision/$file" -o "$data"
sha256sum -c <<SUMS
0d22957b8d4f0f8e6f2913be7b744b2dab5178c3563e0f916312d0d94c28b92b  $data
7fdd6a4285b5ac8ad835c240f604170c104bd4ba6a25290d12cb6d66416efee8  $run/december.nnue
SUMS
```

## Train and export

The repository excludes both evaluation samples. The December sample is required.
The bot sample is optional.

1. Put the December sample in `analysis/december.jsonl`. Use only the labels from the December
   archive. To make the sample again, follow the
   [December notes](https://github.com/jamestjw/oxrequin/blob/v0.1.36/training/december.md#training-data)
   and run the labeler from `v0.1.36`.
2. Put the bot sample in `analysis/bots.json`. It is an array of rows
   `[fen, reference_cp, piece_count, december_cp, stockfish_static_cp]`.
   [`prepare_test80.py`](prepare_test80.py) uses only the first three fields.
3. If you do not have the bot sample, remove its checksum line and
   `--bots analysis/bots.json` from the commands. The run then skips the bias
   measurement and does not keep the bot positions out of training.
4. Train, check, and export each network.

```sh
sha256sum -c <<SUMS
33105f6a7274aafbde16c06b7d2420cffedc54e3adb394bdf9630003de05a0d0  analysis/december.jsonl
6c085f1627a38f0a085a8760c83fab2681bfa455789bb9ea00d388454de19b27  analysis/bots.json
SUMS
"$py" training/prepare_test80.py analysis/december.jsonl "$data" "$run/samples" \
    --bots analysis/bots.json
for width in 128 256 512; do
    "$py" training/train_test80.py "$run/samples" "$data" "$run/w$width" --width "$width"
    "$py" training/export_test80.py "$run/w$width/model.pt" "$run/test80-w$width.nnue" \
        --december "$run/december.nnue" --samples "$run/samples"
done
```
