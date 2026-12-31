# Work on OxRequin

[Build the engine](README.md#build-the-engine-locally) before you run the checks.
Run commands from the repository root.

## Test the engine

Run the tests with assertions enabled. Then check legal move counts through depth 4.

```sh
opam exec -- dune runtest
opam exec -- dune exec --profile release bin/perft.exe -- suite 4
```

Before you change search speed or playing strength, check the [experiment log](EXPERIMENTS.md)
and open pull requests for earlier attempts. Follow the [benchmark and match guide](SEARCH_PERF.md)
to save a baseline and compare revisions. Record the result even if the change fails.

## Check the Python tools

Parse command-line arguments, JSON, and engine output into typed models at the point of input.
Keep `Any` and raw dictionaries out of the rest of the code.

Use [uv](https://docs.astral.sh/uv/) and a fresh virtual environment to run the
[CI checks](.github/workflows/check.yaml) on the CPU. You can skip the training data download.

```sh
uv venv --python 3.12
. .venv/bin/activate
uv pip install -r training/requirements.txt 'pytest==8.*' pyright==1.1.414
skill=.claude/skills/lichess-blunder-analysis/scripts
pyright --warnings
pyright --warnings -p "$skill"
PYTHONPATH=bin python -B -m unittest discover -s test
python -B -m unittest discover -s training
pytest -q "$skill"
```

## Release a new version

Choose a version higher than every existing release. Replace `v1.2.3` with your tag.

```sh
git tag v1.2.3
git push origin v1.2.3
```

The [release workflow](.github/workflows/docker-build.yml) builds the Docker image
for amd64 and arm64, then publishes it as `1.2.3` and `latest`.
The workflow fails without publishing if the tag
doesn't have the form `v1.2.3`, isn't greater than the other tags, or already
has an image.

A released engine reports its version in the UCI name, such as
`id name requin v1.2.3`. Other builds report `id name requin`.
