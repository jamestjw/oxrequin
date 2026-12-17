# Tune pawn evaluation with Texel's method

Start from the engine whose pawn weights you want to improve. Use the
[CCRL 40/15 archive without comments](https://computerchess.org.uk/ccrl/4040/)
or a [Lichess standard monthly PGN archive](https://database.lichess.org/).

Run from the repository root with the OxCaml switch active:

```sh
mkdir -p analysis/texel
python3 -m venv analysis/texel/venv
source analysis/texel/venv/bin/activate
pip install chess numpy scipy zstandard
7z x -so /path/to/ccrl.pgn.7z | PYTHONIOENCODING=latin1 \
  python tuning/sample.py - --games 200000 > analysis/texel/sample.tsv
opam exec -- dune build --profile release tuning/features.exe
_build/default/tuning/features.exe < analysis/texel/sample.tsv > analysis/texel/quiet.txt
OPENBLAS_NUM_THREADS=2 python tuning/fit.py analysis/texel/quiet.txt \
  --weights analysis/texel/weights.json
```

For CCRL, the sampler uses a hash of the moves and result to select about
one game in sixteen across the archive. It takes every ninth ply starting
between plies 18 and 26. `--games` caps the number of selected games.

For Lichess, replace the sampling command with `python tuning/sample.py
/path/to/lichess.pgn.zst --games 50000 > analysis/texel/sample.tsv`. This
uses the dump's single-line movetext and normally finished blitz, rapid and
classical games with both ratings at least 1900. It takes every fifth ply
starting between plies 18 and 22.

Both samplers skip checks and deduplicate by board, turn, castling and en
passant rights. Each row contains a hashed game ID, White's result and a FEN.

`features.exe` keeps positions where a full-window quiescence search agrees
with static evaluation. Save this feature file before changing the engine.
It fixes the sample, phase, original weights and remaining evaluation terms.
Positive indices represent White and negative indices represent Black.
Indices 1–48 cover a2 through h7 relative to the pawn's side. Indices 49–54
count passers on ranks 2 through 7. Indices 55–57 count these features:

- An isolated pawn has no friendly pawns on either adjacent file.
- A backward pawn trails all its neighbours and faces an enemy pawn or
  pawn attack on its next square. Isolated pawns do not count twice.
- A connected pawn has a friendly pawn beside it or defending it.

`fit.py` assigns whole games to training, validation and test sets in an
approximate 80/10/10 split. It fits a logistic scale on the training set
using the original pawn square values without other pawn terms. It minimizes
squared error against White's result with an L2 penalty on changes from
that baseline. Validation selects the penalty after rounding the weights
and applying the engine's score granularity. The reported standard error
groups positions from the same test game. The restricted fit optimizes only
square values and passers on the same games to isolate the effect of the
three new features.

Copy the two grids into the pawn section of `lib/psqt.ml`, leaving ranks
8 and 1 empty. The grids already account for the source table's factor of
two. Copy the rank and structure pairs into `lib/pawns.ml` in engine units. The seventh
rank uses only square values because every pawn there is passed.

Run `opam exec -- dune runtest` and [paired self-play](../SEARCH_PERF.md#compare-evaluation-or-pruning-changes)
at depth 10 before adopting the weights. Lower prediction error on recorded
games does not establish a playing strength gain.
