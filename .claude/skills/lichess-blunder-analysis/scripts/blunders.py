# /// script
# requires-python = ">=3.12"
# dependencies = ["pydantic==2.*", "chess==1.*"]
# ///
import argparse
import datetime
import http.client
import os
import subprocess
import sys
from collections import Counter
from pathlib import Path
from typing import Literal

import chess
import chess.engine
import chess.pgn
from pydantic import TypeAdapter, ValidationError

import endgames
import engines
import lichess
import report
from models import (
    ACCOUNTS,
    GAMES,
    JUDGED,
    REPLAYS,
    REPORTS,
    RUNS,
    STATE,
    Closure,
    Environment,
    Exact,
    Finding,
    Game,
    Hypothesis,
    Judged,
    Key,
    Line,
    Recheck,
    Replay,
    Run,
    State,
    adopt_newest_state,
    digest,
    dump_state,
    is_mistake,
    label,
    load_state,
    worktree_states,
    write,
)

SCAN_DEPTH = 14
CONFIRM_DEPTH = 20
JUDGE = chess.engine.Limit(depth=24, time=15)
SUSPECT = 100
SUSPECT_DECIDED = 550
REPLAYS_PER_SPEED = 3
SPEEDS = (1.0, 0.25)
STAGES = ("run", "environment", "scan", "confirm", "replay")


class AnalyzeOptions(Exact):
    action: Literal["analyze"]
    since: datetime.date | None
    release: str | None
    allow_empty: list[str]


class OtherOptions(Exact):
    action: Literal["finish", "status"]


OPTIONS: TypeAdapter[AnalyzeOptions | OtherOptions] = TypeAdapter(AnalyzeOptions | OtherOptions)


def unfinished() -> Path | None:
    pending = [path for path in sorted(RUNS.glob("*")) if path.is_dir() and not (path / "finished").exists()]
    if len(pending) > 1:
        raise ValueError(f"several unfinished runs: {', '.join(map(str, pending))}; keep one")
    return pending[0] if pending else None


def start(since: datetime.date | None, allow_empty: list[str]) -> Path:
    print(adopt_newest_state(STATE, worktree_states()))
    state = load_state()
    seen = set(state.analyzed_game_ids)
    starts: dict[str, datetime.date] = {}
    raw: dict[str, str] = {}
    games: dict[str, list[Game]] = {}
    for account in ACCOUNTS:
        last = state.account(account).last_successful_search_date
        starts[account] = since or last - datetime.timedelta(days=1)
        raw[account] = lichess.fetch_account(account, starts[account])
        games[account] = lichess.parse_account(raw[account], account, starts[account])
        fresh = sum(game.id not in seen for game in games[account])
        print(f"{account}: {len(games[account])} fetched since {starts[account]}, {fresh} new")
        if not games[account] and account not in allow_empty:
            raise ValueError(
                f"Lichess returned no games for {account}; check https://lichess.org/@/{account}, "
                f"then pass --allow-empty {account} if that is right"
            )
    old = sorted({game for game, _ in state.open_keys()})
    old_raw = lichess.fetch_ids(old) if old else ""
    lichess.parse_ids(old_raw, old)
    now = datetime.datetime.now().astimezone()
    run = Run(
        id=now.strftime("%Y-%m-%d-%H%M%S"),
        date=now.date(),
        state_sha256=digest(STATE),
        since=starts,
        fetched={account: [game.id for game in games[account]] for account in ACCOUNTS},
        new={account: [game.id for game in games[account] if game.id not in seen] for account in ACCOUNTS},
    )
    path = RUNS / run.id
    for account in ACCOUNTS:
        write(path / f"{account}.ndjson", raw[account])
    write(path / "open-positions.ndjson", old_raw)
    unique = {game.id: game for account in ACCOUNTS for game in games[account] if game.id not in seen}
    write(path / "games.json", GAMES.dump_json(list(unique.values())).decode())
    write(path / "run.json", run.model_dump_json(indent=1))
    return path


def positions(games: list[Game]) -> list[tuple[Game, chess.pgn.ChildNode]]:
    return [
        (game, node)
        for game in games
        if game.skip_reason() is None
        for node in game.nodes()
        if node.parent.turn() in game.bots() and len(node.parent.board().piece_map()) > endgames.TABLE_PIECES
    ]


def clocks(game: Game, node: chess.pgn.ChildNode) -> tuple[float, float]:
    if game.clock is None:
        raise ValueError(f"{game.id} has no clock")
    opponent = node.parent
    own = opponent.parent
    start = float(game.clock.initial)
    left = own.clock() if own else None
    against = opponent.clock() if own else None
    return start if left is None else left, start if against is None else against


def judge(depth: int, items: list[tuple[Game, chess.pgn.ChildNode]]) -> list[Judged]:
    limit = chess.engine.Limit(depth=depth)

    def work(engine: chess.engine.SimpleEngine, item: tuple[Game, chess.pgn.ChildNode]) -> Judged:
        game, node = item
        board = node.parent.board()
        best = engines.search(engine, board, limit)
        played = best if best.move == node.move.uci() else engines.search(engine, board, limit, node.move)
        return Judged(
            game=game.id,
            ply=node.ply(),
            san=node.san(),
            fen=board.fen(),
            pieces=len(board.piece_map()),
            clock=clocks(game, node)[0],
            best=best,
            played=played,
        )

    return engines.pool_map(engines.stockfish, len(engines.free_cores()), work, items)


def replay(image: str, games: dict[str, Game], keys: list[tuple[Key, bool]]) -> list[Replay]:
    nodes = {key: games[key[0]].nodes()[key[1] - 1] for key, _ in keys}

    def play(engine: chess.engine.SimpleEngine, job: tuple[Key, float]) -> chess.Move:
        key, speed = job
        node = nodes[key]
        game = games[key[0]]
        if game.clock is None:
            raise ValueError(f"{game.id} has no clock")
        token = object()
        previous = node.parent.parent
        warm = [previous] if isinstance(previous, chess.pgn.ChildNode) else []
        choice: chess.Move | None = None
        for step in [*warm, node]:
            board = step.parent.board()
            own, against = clocks(game, step)
            white, black = (own, against) if board.turn else (against, own)
            limit = chess.engine.Limit(
                white_clock=white * speed,
                black_clock=black * speed,
                white_inc=game.clock.increment * speed,
                black_inc=game.clock.increment * speed,
            )
            choice = engine.play(board, limit, game=token).move
        if choice is None:
            raise ValueError(f"{label(key)}: the engine returned no move")
        return choice

    cores = engines.free_cores()
    jobs = [(key, speed) for key, _ in keys for speed in SPEEDS for _ in range(REPLAYS_PER_SPEED)]
    moves = engines.pool_map(
        lambda: engines.oxrequin(image, cores), max(1, len(cores) // engines.BOT_THREADS), play, jobs
    )
    chosen: dict[Key, list[chess.Move]] = {key: [] for key, _ in keys}
    for (key, _), move in zip(jobs, moves, strict=True):
        chosen[key].append(move)

    def assess(engine: chess.engine.SimpleEngine, item: tuple[Key, chess.Move | None]) -> Line:
        key, move = item
        return engines.search(engine, nodes[key].parent.board(), JUDGE, move)

    wanted = list(
        dict.fromkeys(
            (key, move) for key, _ in keys for move in (None, nodes[key].move, *chosen[key])
        )
    )
    lines = dict(
        zip(wanted, engines.pool_map(engines.stockfish, len(engines.free_cores()), assess, wanted), strict=True)
    )
    return [
        Replay(
            game=key[0],
            ply=key[1],
            known=known,
            best=max(
                (lines[key, move] for move in (None, nodes[key].move, *chosen[key])),
                key=lambda line: line.value,
            ),
            played=lines[key, nodes[key].move],
            choices=[lines[key, move] for move in chosen[key][:REPLAYS_PER_SPEED]],
            quick_choices=[lines[key, move] for move in chosen[key][REPLAYS_PER_SPEED:]],
        )
        for key, known in keys
    ]


def check_keys(name: str, found: list[Key], expected: list[Key]) -> None:
    if sorted(found) != sorted(expected):
        raise ValueError(f"{name} does not cover the expected positions; delete it and run analyze again")


class Results:
    def __init__(self, path: Path) -> None:
        self.path = path
        self.run = Run.model_validate_json((path / "run.json").read_text())
        self.games = GAMES.validate_json((path / "games.json").read_text())
        expected = {game for ids in self.run.new.values() for game in ids}
        if {game.id for game in self.games} != expected:
            raise ValueError(f"{path}/games.json does not match run.json")
        self.state = load_state()
        old = sorted({game for game, _ in self.state.open_keys()})
        self.old = lichess.parse_ids((path / "open-positions.ndjson").read_text(), old) if self.current() else []

    def current(self) -> bool:
        return digest(STATE) == self.run.state_sha256

    def require_current(self) -> None:
        if not self.current():
            raise ValueError(f"{STATE} changed since this run started; delete {self.path} and start again")

    def environment(self) -> Environment:
        return Environment.model_validate_json((self.path / "environment.json").read_text())

    def scan(self) -> list[Judged]:
        found = JUDGED.validate_json((self.path / "scan.json").read_text())
        expected = [(game.id, node.ply()) for game, node in positions(self.games)]
        check_keys(f"{self.path}/scan.json", [row.key() for row in found], expected)
        return found

    def suspects(self) -> set[Key]:
        return {row.key() for row in self.scan() if is_mistake(row.best, row.played, SUSPECT, SUSPECT_DECIDED)}

    def confirmed(self) -> list[Judged]:
        found = JUDGED.validate_json((self.path / "confirm.json").read_text())
        check_keys(f"{self.path}/confirm.json", [row.key() for row in found], list(self.suspects()))
        return found

    def replay_keys(self) -> list[tuple[Key, bool]]:
        fresh = sorted(row.key() for row in self.confirmed() if is_mistake(row.best, row.played))
        return [(key, True) for key in self.state.open_keys()] + [(key, False) for key in fresh]

    def replays(self) -> list[Replay]:
        found = REPLAYS.validate_json((self.path / "replay.json").read_text())
        check_keys(f"{self.path}/replay.json", [row.key() for row in found], [key for key, _ in self.replay_keys()])
        return found

    def report(self) -> Path:
        return REPORTS / f"{self.run.id}.md"


def analyze(options: AnalyzeOptions) -> None:
    path = unfinished()
    if path is None:
        path = start(options.since, options.allow_empty)
    elif not (path / "run.json").exists():
        raise ValueError(f"{path} stopped while fetching; delete it and start again")
    else:
        print(f"resuming {path}")
    results = Results(path)
    results.require_current()
    if not (path / "environment.json").exists():
        write(path / "environment.json", engines.check(options.release).model_dump_json(indent=1))
    environment = results.environment()
    print(f"{environment.engine} from {environment.image}, {environment.tables} tables verified and probed")
    if environment.commits_after_release:
        print(f"note: origin/main is {environment.commits_after_release} commits ahead of this release")
    if not (path / "scan.json").exists():
        rows = judge(SCAN_DEPTH, positions(results.games))
        write(path / "scan.json", JUDGED.dump_json(rows, indent=1).decode())
    print(f"scan: {len(results.scan())} moves, {len(results.suspects())} suspects")
    if not (path / "confirm.json").exists():
        suspects = results.suspects()
        items = [item for item in positions(results.games) if (item[0].id, item[1].ply()) in suspects]
        write(path / "confirm.json", JUDGED.dump_json(judge(CONFIRM_DEPTH, items), indent=1).decode())
    keys = results.replay_keys()
    print(f"confirm: {sum(not known for _, known in keys)} mistakes; {sum(known for _, known in keys)} still open")
    if not (path / "replay.json").exists():
        games = {game.id: game for game in [*results.games, *results.old]}
        rows = replay(environment.image, games, keys)
        write(path / "replay.json", REPLAYS.dump_json(rows, indent=1).decode())
    outcomes = Counter(row.closed_reason() or "open" for row in results.replays())
    print("replay: " + (", ".join(f"{count} {name}" for name, count in outcomes.most_common()) or "nothing to replay"))
    if not results.report().exists():
        text = report.render(
            results.run,
            environment,
            results.games,
            results.old,
            results.scan(),
            results.confirmed(),
            results.replays(),
            endgames.missed_wins(results.games, engines.TABLES),
        )
        write(results.report(), text)
    print(f"report: {results.report()}")
    print("next: replace each TODO in the report, then run finish")


def finding(row: Replay, game: Game, report: str) -> Finding:
    node = game.nodes()[row.ply - 1]
    return Finding(
        account=game.bots()[node.parent.turn()],
        game_id=row.game,
        ply=row.ply,
        move=node.san(),
        local_date=datetime.datetime.fromtimestamp(game.createdAt / 1000).date().isoformat(),
        pre_fen=node.parent.board().fen(),
        report=report,
    )


def recheck(row: Replay, environment: Environment, today: str) -> Recheck:
    reason = row.closed_reason()
    build = f"{environment.image} ({environment.engine}), {environment.tables} Syzygy tables"
    result = Recheck(
        closed=reason is not None,
        status="no longer relevant" if reason else f"repeated in {row.bad()} of {len(row.all_choices())} replays",
        build=build,
        evidence=f"Stockfish: best {row.best.san} {row.best.value:+}, played {row.played.san} {row.played.value:+}",
        replayed=[f"{line.san} {line.value:+}" for line in row.choices],
        replayed_with_quarter_time=[f"{line.san} {line.value:+}" for line in row.quick_choices],
        rechecked_on=today,
    )
    if reason is None:
        return result
    return Closure.model_validate(
        dict(result) | {"closed_reason": reason, "closed_on": today, "closed_build": build}
    )


def record_games(state: State, run: Run, report: str) -> None:
    for account, ids in run.new.items():
        progress = state.account(account)
        state.accounts[account] = progress
        progress.analyzed_game_ids = list(dict.fromkeys([*progress.analyzed_game_ids, *ids]))
        progress.last_successful_search_date = run.date
        progress.reports = [*progress.reports, report]
        state.analyzed_game_ids = list(dict.fromkeys([*state.analyzed_game_ids, *ids]))
    state.last_successful_search_date = run.date
    state.reports = [*state.reports, report]


def updated_state(results: Results, environment: Environment) -> State:
    state = results.state.model_copy(deep=True)
    games = {game.id: game for game in [*results.games, *results.old]}
    path = str(results.report())
    entries: dict[Key, list[Hypothesis]] = {}
    for entry in state.hypotheses:
        if key := entry.key():
            entries.setdefault(key, []).append(entry)
    for row in results.replays():
        key = row.key()
        if key not in entries:
            entries[key] = [Hypothesis.new(finding(row, games[row.game], path))]
            state.hypotheses += entries[key]
        result = recheck(row, environment, results.run.date.isoformat())
        for entry in entries[key]:
            entry.update(result)
        if result.closed:
            state.closed_positions.append(label(key))
    state.closed_positions = sorted(set(state.closed_positions))
    record_games(state, results.run, path)
    return State.model_validate_json(dump_state(state))


def finish() -> None:
    path = unfinished()
    if path is None:
        raise ValueError("there is no unfinished run")
    results = Results(path)
    if str(results.report()) in results.state.reports:
        write(path / "finished", results.run.date.isoformat())
        print("the tracker already holds this run")
        return
    results.require_current()
    if missing := [name for name in STAGES if not (path / f"{name}.json").exists()]:
        raise ValueError(f"{path} has no {', '.join(missing)} step; run analyze again")
    text = results.report().read_text()
    if report.TODO in text:
        raise ValueError(f"{results.report()} still has a {report.TODO}")
    if absent := [heading for heading in report.HEADINGS if heading not in text]:
        raise ValueError(f"{results.report()} lacks {', '.join(absent)}")
    before = results.state
    after = updated_state(results, results.environment())
    if set(before.closed_positions) - set(after.closed_positions):
        raise ValueError("a closed position would be reopened")
    write(path / "state-before.json", STATE.read_text())
    write(STATE, dump_state(after))
    write(path / "finished", results.run.date.isoformat())
    print(
        f"tracker: {len(after.analyzed_game_ids) - len(before.analyzed_game_ids)} games added, "
        f"{len(after.closed_positions) - len(before.closed_positions)} positions closed, "
        f"{len(after.open_keys())} open"
    )


def status() -> None:
    state = load_state()
    for account, progress in state.accounts.items():
        print(f"{account}: searched through {progress.last_successful_search_date}, {len(progress.analyzed_game_ids)} games")
    print(f"{len(state.open_keys())} open positions, {len(state.closed_positions)} closed")
    path = unfinished()
    if path is None:
        print("no unfinished run")
        return
    done = [name for name in STAGES if (path / f"{name}.json").exists()]
    print(f"unfinished run {path}: {', '.join(done) or 'nothing'} done")
    if (path / "run.json").exists():
        results = Results(path)
        print("tracker unchanged since it started" if results.current() else "the tracker changed since it started")
        if results.report().exists():
            print(f"report: {results.report()}, {results.report().read_text().count(report.TODO)} TODO left")


def main() -> None:
    parser = argparse.ArgumentParser()
    actions = parser.add_subparsers(dest="action", required=True)
    first = actions.add_parser("analyze")
    first.add_argument("--since", type=datetime.date.fromisoformat)
    first.add_argument("--release")
    first.add_argument("--allow-empty", action="append", default=[], choices=ACCOUNTS)
    actions.add_parser("finish")
    actions.add_parser("status")
    options = OPTIONS.validate_python(vars(parser.parse_args()))
    os.chdir(subprocess.run(["git", "rev-parse", "--show-toplevel"], check=True, capture_output=True, text=True).stdout.strip())
    if isinstance(options, AnalyzeOptions):
        analyze(options)
    elif options.action == "finish":
        finish()
    else:
        status()


if __name__ == "__main__":
    sys.stdout = open(sys.stdout.fileno(), "w", buffering=1, closefd=False)
    try:
        main()
    except ValidationError as error:
        problems = error.errors(include_input=False, include_url=False)
        print(f"error: {error.title}: {problems[:5]}", file=sys.stderr)
        sys.exit(1)
    except (OSError, ValueError, chess.engine.EngineError, http.client.HTTPException) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
