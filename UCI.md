# OxRequin UCI reference

## Time control

`go` uses the clock for the side to move. All times are in milliseconds.

| Argument | Meaning |
| --- | --- |
| `wtime`, `btime` | Time left for White and Black. |
| `winc`, `binc` | Increment per move for White and Black. Each defaults to zero. |
| `movestogo` | Moves until the next time control. The default is 20. The engine limits the value to 1 through 50. |
| `movetime` | Time for this move. Takes precedence over the clocks. |
| `depth` | Maximum search depth in plies. The default is 64 with a time budget and 5 without one. |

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

## Hash table

The hash table keeps its entries between `go` commands. `ucinewgame` clears it.

## SyzygyPath

`OXREQUIN_SYZYGY_PATH` sets the startup path. The Docker image defaults to
`/app/syzygy`. Local builds default to `<empty>`. A UCI command overrides
the path for the current session.

| Command | Effect |
| --- | --- |
| `setoption name SyzygyPath value /path/to/tables` | Loads WDL files with the `.rtbw` extension. |
| `setoption name SyzygyPath value <empty>` | Disables probes. |

Unix paths use `:` between directories. Windows paths use `;`.
The `tbhits` field counts successful probes and appears only when the count is positive.

### Probe conditions

OxRequin probes positions below the root when the halfmove clock is zero
and neither side has castling rights. If a table is missing, the search continues.

The engine scores cursed wins and blessed losses as draws under the
fifty-move rule. It assigns wins and losses scores distinct from checkmate.
The search chooses the root move. OxRequin does not use distance-to-zero
tables, so a winning score does not guarantee progress toward a win.

### Docker image contents

The [Dockerfile](Dockerfile) links [Fathom](https://github.com/jdart1/Fathom/blob/c9c6fef0dddc05d2e242c183acf5833149ab676d/LICENSE)
statically under the MIT license. OxRequin uses GPL-3.0-only.
The build downloads about 378 MiB of [WDL tables](https://tablebase.lichess.ovh/tables/standard/3-4-5-wdl/)
and verifies each file against [the SHA-256 manifest](deploy/syzygy.sha256).
`wc -l < deploy/syzygy.sha256` reports the number of tables in the image.
