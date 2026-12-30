# OxRequin UCI reference

## Evaluation

The Docker image sets `OXREQUIN_EVAL_FILE=/app/networks/oxrequin.nnue`
to load the bundled [December network](training/december.md) at startup.

For a local build, use `--eval-file networks/oxrequin.nnue` from the repository
root or set `OXREQUIN_EVAL_FILE` to an absolute path. The command-line flag
takes precedence. Without a flag or a nonempty environment variable, the
engine starts with classical evaluation. An invalid startup file stops the
process. The `uci` response reports the startup path as the `EvalFile` default.

To change the network during a session, send:

```text
setoption name EvalFile value /path/to/model.nnue
isready
```

The engine reports `info string EvalFile` followed by the BLAKE2b-256
fingerprint of the loaded file. Use `setoption name EvalFile value <empty>`
to return to classical evaluation. A failed load reports `EvalFile error`
and keeps the current evaluator. The engine waits for any active search
before switching. A successful switch clears cached evaluations and the
transposition table. The selection persists across `ucinewgame`.

The UCI engine name includes the fingerprint when a network is active.
The engine accepts single-output
`OXNNUE02`, [phase-specific](training/phase-experiment.md) `OXNNUE03`
and [interpolated](training/interpolation.md) `OXNNUE04`
files with safe signed 16-bit accumulators.

## Parallel search

`setoption name Threads value 4` selects four search workers, including
the main worker. The default is one. The `uci` response gives the maximum
for this host. OxRequin limits numeric requests to the advertised range.
Workers stay available between moves and games.

With multiple workers, OxRequin uses **Lazy SMP**. Each worker searches
the same position, increasing depth at its own pace. They share a
transposition table, a cache of positions they have already searched.
For example, two sequences of moves can lead to the same position. If
one worker has already found a strong reply there, another can try that
reply first or use the saved score bound to skip the line.

The workers keep their own move rankings. They encounter cached results
at different times, so repeated searches can produce different lines.
The main worker manages the clock and chooses the move. `stop` ends the
search and returns one `bestmove` from the last completed depth.
`isready` can return `readyok` during a search. A queued `quit` waits for
a search with a limit to finish. Send `stop` before `quit` to interrupt it.

The `info` line reports the main worker's depth, score and principal
variation. With multiple workers, `nodes` includes work reported by the
helpers and `nps` uses elapsed wall time. Workers can visit the same
position, so a higher node count alone does not measure playing strength.

See [how a search runs](SEARCH_FLOW.md) for the worker lifecycle and a
step-by-step example of iterative deepening.

## Time control

`go` uses the clock for the side to move. All times are in milliseconds.

| Argument | Meaning |
| --- | --- |
| `wtime`, `btime` | Time left for White and Black. |
| `winc`, `binc` | Increment per move for White and Black. Each defaults to zero. |
| `movestogo` | Moves until the next time control. The default is 20. The engine limits the value to 1 through 50. |
| `movetime` | Time for this move. It takes precedence over the clocks. |
| `depth` | Optional depth limit in plies, up to 128. |
| `infinite` | Search to 128 plies and send `bestmove` only after `stop`. A `go` command without a depth, a clock or a `movetime` does the same. |

An `infinite` search also stops when the engine reads a command that waits for
the search, such as `position` or `quit`, and at the end of the input. The
engine ignores `nodes`, `mate` and `searchmoves`, so `go nodes 1000`
also searches until `stop`.

`setoption name Move Overhead value N` reserves time for network and GUI
delays. The default is 30 ms. The engine limits `N` to 0 through 5000 ms.

### Search limits

With `movetime`, both limits equal `max(1, movetime - overhead)`.
With a clock, the engine uses integer division to calculate the limits:

```text
available = max(1, time - overhead)
soft = max(1, min(available / movestogo + increment * 3 / 4, available / 2))
hard = max(soft, min(4 * soft, available / 2))
```

The engine always finishes depth 1. After each depth, the engine stops if
twice the elapsed time reaches the soft limit. At the hard limit, the engine
stops the current search and returns the best move from the last completed depth.

If the soft limit is below the hard limit, the engine adjusts the soft limit
after each depth from depth 5:

- It stops sooner when the best move stays the same from depth to depth, or
  when that move took most of the search effort.
- It searches longer when the score falls.

### Pondering

The engine can think during the opponent's turn. `bestmove e2e4 ponder e7e5`
names the reply that the engine expects. It omits `ponder` when it has none.

1. The GUI plays `e2e4`, sends the position after `e7e5`, then sends
   `go ponder` with the usual clock arguments.
2. If the opponent plays `e7e5`, the GUI sends `ponderhit`. The search
   continues as a normal one.
3. If the opponent plays another move, the GUI sends `stop`, ignores the
   `bestmove`, and starts a new search.

The engine sends no `bestmove` before `ponderhit` or `stop`. The time limits
count from `go ponder`, so the engine can move at once after `ponderhit` if it
has already used its budget. The time saved stays on the clock for later moves.

The `Ponder` option tells the GUI that the engine supports pondering. Its value
does not change the search.

## Hash table

`setoption name Hash value 256` allocates a 256 MB transposition table. The
default is 24 MB. OxRequin limits the size to 1 through 32768 MB.

The engine allocates the new table before it releases the old one, so leave
enough free memory for both. If the allocation fails, the engine sends an
`info string` message and keeps the current table.

All workers share one table. The table keeps its entries between `go` commands
and when `Threads` changes. `ucinewgame` and a new `Hash` size clear it.

Each worker also has its own move history, which records how well quiet moves
have done. It lasts between `go` commands. `ucinewgame`, a change of `Threads`
and a successful `EvalFile` switch clear it.

## SyzygyPath

`OXREQUIN_SYZYGY_PATH` sets the startup path. The Docker image defaults to
`/app/syzygy`. Local builds default to `<empty>`. A UCI command overrides
the path for the current session.

| Command | Effect |
| --- | --- |
| `setoption name SyzygyPath value /path/to/tables` | Loads WDL files (`.rtbw`) and DTZ files (`.rtbz`). |
| `setoption name SyzygyPath value <empty>` | Disables probes. |

Unix paths use `:` between directories. Windows paths use `;`.
The `tbhits` field counts successful probes and appears only when the count is positive.

### Probe conditions

If the root has a distance-to-zero (DTZ) table and neither side has castling rights,
OxRequin looks up every legal move before the search. It searches only the moves that
keep the best result. Until a position repeats or the fifty-move limit is close, all
safe wins count as equal. After that, OxRequin searches only the moves that reach a
capture, a pawn move, or mate soonest. It does not probe below that root, so the
search can tell a short mate from a long one.

Without the DTZ table, the search chooses the root move. It probes the WDL tables
below the root when the halfmove clock is zero and neither side has castling rights.
If a table is missing, the search continues.

The engine scores cursed wins and blessed losses as draws under the
fifty-move rule. It assigns wins and losses scores distinct from checkmate.
Without the DTZ table, a winning score does not guarantee progress toward a win.

### Docker image contents

The [Dockerfile](Dockerfile) links [Fathom](https://github.com/jdart1/Fathom/blob/c9c6fef0dddc05d2e242c183acf5833149ab676d/LICENSE)
statically under the MIT license. OxRequin uses GPL-3.0-only.
The tables come from the image `ghcr.io/jamestjw/oxrequin-syzygy`, so an engine build does
not download them from Lichess. They are 378 MiB of [WDL tables](https://tablebase.lichess.ovh/tables/standard/3-4-5-wdl/)
and 27 MiB of [DTZ tables](https://tablebase.lichess.ovh/tables/standard/3-4-5-dtz/).
CI checks each file against [the SHA-256 manifest](deploy/syzygy.sha256).

The 40 DTZ tables cover every ending with three or four pieces. They also cover rook
and pawn against rook, and the endings that it can turn into. The full set of 145
takes 561 MiB. To add the others, mount their directory and add it to the path.

When you add a DTZ table to the manifest, also add the table of every ending that a
capture or a promotion can reach. Without those tables, the engine can enter a won
ending and not finish it.

`wc -l < deploy/syzygy.sha256` reports the number of tables in the image.

To change the tables:

1. Edit `deploy/syzygy.sha256` and push the branch. The
   [table workflow](.github/workflows/syzygy-image.yml) downloads the files from Lichess,
   verifies them, and publishes a new image.
2. Copy the image name and digest from the summary of that workflow run into the first
   line of the `Dockerfile`.
