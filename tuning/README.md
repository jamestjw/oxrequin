# Tune pawn evaluation with Texel's method

Start from the engine whose pawn weights you want to improve. Use a
[Lichess standard monthly PGN archive](https://database.lichess.org/).
The sampler expects the archive's one-line movetext format.

Run from the repository root with the OxCaml switch active:

```sh
mkdir -p analysis/texel
python3 -m venv analysis/texel/venv
source analysis/texel/venv/bin/activate
pip install chess numpy scipy zstandard
python tuning/sample.py /path/to/lichess_db_standard_rated_2022-01.pgn.zst \
  --games 50000 > analysis/texel/sample.tsv
opam exec -- dune build --profile release tuning/features.exe
_build/default/tuning/features.exe < analysis/texel/sample.tsv > analysis/texel/quiet.txt
OPENBLAS_NUM_THREADS=2 python tuning/fit.py analysis/texel/quiet.txt
```

The sampler takes normally finished blitz, rapid and classical games with
both ratings at least 1900. It takes every fifth ply starting between plies
18 and 22, skips checks and deduplicates by board, turn, castling and en
passant rights. Each row contains a hashed game ID, White's result and a FEN.

`features.exe` keeps positions where a full-window quiescence search agrees
with static evaluation. Save this feature file before changing the engine.
It fixes the sample, phase, original weights and remaining evaluation terms.
Positive indices represent White and negative indices represent Black.
Indices 1–48 cover a2 through h7 relative to the pawn's side. Indices 49–54
count passers on ranks 2 through 7.

`fit.py` assigns whole games to training, validation and test sets in an
approximate 80/10/10 split. It fits a logistic scale on the training set
using the original pawn square values without passer bonuses. It minimizes
squared error against White's result with an L2 penalty on changes from
that baseline. Validation selects the penalty after rounding the weights
and applying the engine's score granularity. The reported standard error
groups positions from the same test game.

Copy the two grids into the pawn section of `lib/psqt.ml`, leaving ranks
8 and 1 empty. The grids already account for the source table's factor of
two. Copy the rank pairs into `lib/pawns.ml` in engine units. The seventh
rank uses only square values because every pawn there is passed.

Run `opam exec -- dune runtest` and [paired self-play](../SEARCH_PERF.md#compare-evaluation-or-pruning-changes)
at depth 10 before adopting the weights. Lower prediction error on human
games does not establish a playing strength gain.
