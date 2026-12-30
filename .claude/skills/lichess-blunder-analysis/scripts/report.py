from collections import Counter

import chess

from endgames import MissedWin
from models import ACCOUNTS, DECIDED, Environment, Game, Judged, Key, Line, Replay, Run, is_mistake, label

TODO = "TODO"
HEADINGS = ("## What the mistakes have in common", "## Experiment ideas")
BALANCED = 400
DRIFT_WINDOW = 15
LOST = -200


def results_table(run: Run, games: dict[str, Game]) -> list[str]:
    lines = [
        "| Bot | Games | Wins | Draws | Losses | Points | Expected from ratings |",
        "|---|---:|---:|---:|---:|---:|---:|",
    ]
    for account in ACCOUNTS:
        points: list[float] = []
        expected = 0.0
        unrated = 0
        for game in (games[id] for id in run.new[account]):
            color = next(color for color, name in game.bots().items() if name == account)
            points.append(game.score(color))
            ratings = game.ratings(color)
            if ratings is None:
                unrated += 1
            else:
                expected += 1 / (1 + 10 ** ((ratings[1] - ratings[0]) / 400))
        note = f" ({unrated} unrated left out)" if unrated else ""
        lines.append(
            f"| {account} | {len(points)} | {points.count(1.0)} | {points.count(0.5)} | {points.count(0.0)} "
            f"| {sum(points):g} | {expected:.1f}{note} |"
        )
    return lines


def rate_table(scan: list[Judged]) -> list[str]:
    near = [row for row in scan if abs(row.best.value) <= BALANCED]
    groups = [("All", near)]
    for low, high in ((25, 32), (13, 24), (6, 12)):
        groups.append((f"{low} to {high} pieces", [row for row in near if low <= row.pieces <= high]))
    for low, high, name in ((60, float("inf"), "60 s or more"), (20, 60, "20 to 60 s"), (0, 20, "under 20 s")):
        groups.append((f"{name} on the clock", [row for row in near if low <= row.clock < high]))
    lines = ["| Positions | Moves | Average loss (cp) | 100 cp or more, per 1,000 moves |", "|---|---:|---:|---:|"]
    for name, rows in groups:
        if rows:
            average = sum(min(1000, row.loss()) for row in rows) / len(rows)
            big = 1000 * sum(row.loss() >= 100 for row in rows) / len(rows)
            lines.append(f"| {name} | {len(rows):,} | {average:.1f} | {big:.1f} |")
    return lines


def drift(games: dict[str, Game], scan: list[Judged]) -> str:
    rows: dict[tuple[str, chess.Color], list[Judged]] = {}
    for row in scan:
        rows.setdefault((row.game, row.ply % 2 == 1), []).append(row)
    sudden = gradual = 0
    for (id, color), moves in rows.items():
        moves.sort(key=lambda row: row.ply)
        if games[id].score(color) != 0:
            continue
        turn = next((index for index, row in enumerate(moves) if row.played.value <= LOST), None)
        if turn is None:
            continue
        window = moves[max(0, turn - DRIFT_WINDOW + 1) : turn + 1]
        if any(row.loss() >= 100 for row in window):
            sudden += 1
        else:
            gradual += 1
    return (
        f"Of {sudden + gradual} losses that reached {LOST / 100:.2f}, {sudden} had a move that lost 100 cp or more "
        f"among the {DRIFT_WINDOW} bot moves up to that point. The other {gradual} slipped away in smaller steps."
    )


def link(game: Game, key: Key) -> str:
    node = game.nodes()[key[1] - 1]
    dots = "." if key[1] % 2 else "..."
    return f"[{key[0]} {(key[1] + 1) // 2}{dots}{node.san()}](https://lichess.org/{key[0]}#{key[1]})"


def missed_table(missed: list[MissedWin]) -> list[str]:
    if not missed:
        return ["None."]
    return [
        "| Won from | Bot | Ending, bot first | What happened |",
        "|---|---|---|---|",
        *(
            f"| [{row.game} move {(row.ply + 1) // 2}](https://lichess.org/{row.game}#{row.ply}) "
            f"| {row.account} | {row.ending} | {row.reason} |"
            for row in missed
        ),
    ]


def summary(choices: list[Line]) -> str:
    counts = Counter((line.san, line.value) for line in choices)
    return ", ".join(f"{count}x {san} ({value:+})" for (san, value), count in counts.most_common())


def render(
    run: Run,
    environment: Environment,
    new: list[Game],
    old: list[Game],
    scan: list[Judged],
    confirmed: list[Judged],
    replays: list[Replay],
    missed: list[MissedWin],
) -> str:
    games = {game.id: game for game in [*old, *new]}
    still_open = [row for row in replays if row.closed_reason() is None]
    closed = [row for row in replays if row.closed_reason() is not None]
    skipped = [f"{game.id} ({reason})" for game in new if (reason := game.skip_reason())]
    mistakes = sum(is_mistake(row.best, row.played) for row in confirmed)
    lines = [
        f"# Blunder analysis, {run.id}\n",
        f"{len(new)} new games. {len(still_open)} positions remain open and {len(closed)} are closed for good.\n",
        "## Results\n",
        *results_table(run, games),
        "",
        "## Error rate\n",
        f"Stockfish depth 14, more than five pieces, best score within {BALANCED} cp of equal.\n",
        *rate_table(scan),
        "",
        drift(games, scan) + "\n",
        f"## Tablebase wins that were not won ({len(missed)})\n",
        "New games where the bot had a win with five pieces or fewer, but did not win.\n",
        *missed_table(missed),
        "",
        f"## Still open ({len(still_open)})\n",
        "Scores are centipawns from the bot's side. Mates count as 10,000 minus the distance.\n",
        "| Move | New | Best | Played | Current build chose | With a quarter of the time | Bad choices |",
        "|---|---|---|---:|---|---|---:|",
    ]
    for row in sorted(still_open, key=lambda row: (-row.bad(), row.key())):
        full, quick = (summary(lines) for lines in (row.choices, row.quick_choices))
        lines.append(
            f"| {link(games[row.game], row.key())} | {'no' if row.known else 'yes'} "
            f"| {row.best.san} ({row.best.value:+}) | {row.played.value:+} | {full} | {quick} "
            f"| {row.bad()} of {len(row.all_choices())} |"
        )
    lines += ["", f"## Closed ({len(closed)})\n", "| Reason | Older positions | New positions |", "|---|---:|---:|"]
    counts = Counter((row.closed_reason(), row.known) for row in closed)
    for reason in sorted({name for name, _ in counts if name}):
        lines.append(f"| {reason} | {counts[reason, True]} | {counts[reason, False]} |")
    lines += ["", f"Closed: {', '.join(label(row.key()) for row in closed) or 'none'}.\n"]
    lines += [f"{HEADINGS[0]}\n", f"{TODO}: findings, each marked measured, inferred, or guess.\n"]
    lines += [f"{HEADINGS[1]}\n", f"{TODO}: ideas that EXPERIMENTS.md and the open pull requests do not cover.\n"]
    lines += [
        "## Method\n",
        *(
            f"- **{account}:** {len(run.fetched[account])} games fetched since {run.since[account]}, "
            f"{len(run.new[account])} new."
            for account in ACCOUNTS
        ),
        f"- **Skipped games:** {', '.join(skipped) or 'none'}.",
        f"- **Engine:** `{environment.image}` (`{environment.image_id[:19]}`), {environment.engine}, "
        f"{environment.commits_after_release} commits behind `origin/main`.",
        f"- **Reference:** {environment.stockfish}.",
        f"- **Tables:** all {environment.tables} files match `deploy/syzygy.sha256`. A test position gave "
        f"{environment.engine_table_hits} hits in OxRequin and {environment.stockfish_table_hits} in Stockfish. "
        "Moves with five pieces or fewer are not scored, only checked for missed wins.",
        f"- **Steps:** depth 14 on {len(scan):,} moves, depth 20 on {len(confirmed)} suspects, {mistakes} mistakes. "
        f"Each mistake and each open position was replayed with two threads, three times with the clocks from "
        "the game and three times with a quarter of the time, then judged by Stockfish at depth 24 or 15 s.",
        f"- **A mistake** loses at least 150 cp from a position better than -{DECIDED} and leaves the bot below "
        f"+{DECIDED}. A position closes when none of its replays makes a mistake.",
    ]
    return "\n".join(lines) + "\n"
