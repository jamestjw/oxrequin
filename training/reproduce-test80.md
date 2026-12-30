# Reproduce the Test80 networks

Follow these steps to train and export the three [Test80 networks](test80.md). You
need Linux, an NVIDIA GPU, Python 3.12, Rust 1.95, CUDA 12.8, `uv`, and the project's
OxCaml switch. The data file takes 11 GB.

Training is not deterministic. Your networks will be similar to ours, not identical.

## Prepare the tools and the data

1. Set `CUDA_PATH` to the CUDA toolkit directory.
2. From the repository root, install the Python packages, build the evaluator, and
   download the data. Use a new output directory.

```sh
set -eu
run=analysis/test80
mkdir -p "$run/data"
uv venv --python 3.12 "$run/env"
py="$run/env/bin/python"
uv pip install --python "$py" chess==1.11.2 numpy==2.2.6 pydantic==2.12.5 zstandard==0.23.0
env -i HOME="$HOME" PATH="$PATH" opam exec --switch=5.4.0+ox -- \
    dune build --profile release bin/eval_positions.exe
git show v0.1.35:networks/oxrequin.nnue > "$run/december.nnue"

file=test80-2022-08-aug-16tb7p.v6-dd.min.binpack
data="$run/data/$file"
revision=1e095a758c630bc58d0b6dac4da44fcd38ac89c2
curl -fL "https://huggingface.co/datasets/official-stockfish/master-binpacks/resolve/$revision/$file" -o "$data"
sha256sum -c <<EOF
0d22957b8d4f0f8e6f2913be7b744b2dab5178c3563e0f916312d0d94c28b92b  $data
7fdd6a4285b5ac8ad835c240f604170c104bd4ba6a25290d12cb6d66416efee8  $run/december.nnue
EOF
```

## Build the trainer

[`ox.rs`](ox.rs) builds as a Bullet example. The pinned `Cargo.lock` selects
`sfbinpack` 0.6.4.

```sh
git clone https://github.com/jw1912/bullet "$run/bullet"
git -C "$run/bullet" checkout --detach 70eebb8db94f873a35cfe9e6b617cece8a3ea2ec
mkdir -p "$run/bullet/crates/bullet_lib/examples"
cp training/ox.rs "$run/bullet/crates/bullet_lib/examples/ox.rs"
export LD_LIBRARY_PATH="$CUDA_PATH/lib64:${LD_LIBRARY_PATH:-}"
cargo build --locked --manifest-path "$run/bullet/Cargo.toml" \
    --release -p bullet_lib --features cuda --example ox
ox="$run/bullet/target/release/examples/ox"
```

## Train and export

The two evaluation samples are not in this repository.

1. Put the [December sample](december.md#training-data) in `analysis/december.jsonl`. Use
   only the labels from the December archive.
2. Put the bot sample in `analysis/bots.json`. It is an array of rows
   `[fen, reference_cp, piece_count, december_cp, stockfish_static_cp]`.
   [`prepare_test80.py`](prepare_test80.py) reads only the first three fields.
3. If you do not have the bot sample, remove its checksum line and
   `--bots analysis/bots.json` from the commands. The run then skips the bias
   measurement and does not keep the bot positions out of training.
4. Train, check, and export each network.

```sh
sha256sum -c <<EOF
33105f6a7274aafbde16c06b7d2420cffedc54e3adb394bdf9630003de05a0d0  analysis/december.jsonl
6c085f1627a38f0a085a8760c83fab2681bfa455789bb9ea00d388454de19b27  analysis/bots.json
EOF
"$py" training/prepare_test80.py analysis/december.jsonl "$run" --bots analysis/bots.json
"$ox" reserve "$run" "$data"
for width in 128 256 512; do
    "$ox" train "$run" "$data" "$width"
    case "$width" in
        128) last=24 ;;
        256|512) last=96 ;;
    esac
    checkpoint="$run/checkpoints/test80-w$width-$last"
    "$ox" verify "$run" "$checkpoint" "$width"
    "$py" training/export_test80.py "$checkpoint/raw.bin" "$run/test80-w$width.nnue" \
        --december "$run/december.nnue" --samples "$run"
done
```

## Repeat only the export

If you have our raw checkpoints, you can export them again with the original
multipliers. You need neither CUDA nor the samples. After a new training run, use the
commands above instead, because each network needs its own multiplier.

```sh
"$py" training/export_test80.py "$run/checkpoints/test80-w128-24/raw.bin" \
    "$run/replay-128.nnue" --multiplier 1.4284474975938792
"$py" training/export_test80.py "$run/checkpoints/test80-w256-96/raw.bin" \
    "$run/replay-256.nnue" --multiplier 1.3647286430714303
"$py" training/export_test80.py "$run/checkpoints/test80-w512-96/raw.bin" \
    "$run/replay-512.nnue" --multiplier 1.2910921888033045
```

Compare the results with the [published checksums](test80.md#sha-256-checksums).
