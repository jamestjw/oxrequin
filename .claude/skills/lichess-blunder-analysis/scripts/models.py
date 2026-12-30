import datetime
import hashlib
import io
import subprocess
from pathlib import Path
from typing import Annotated, Self

import chess
import chess.pgn
from pydantic import BaseModel, ConfigDict, Field, StringConstraints, TypeAdapter, model_validator

ACCOUNTS = ("babysharkdoodoodoo", "RequinIsBack", "LeaMoreau")
STATE = Path("analysis/state.json")
RUNS = Path("analysis/runs")
REPORTS = Path("analysis/reports")
DECIDED = 450
MISTAKE = 150

GameId = Annotated[str, StringConstraints(pattern=r"^[A-Za-z0-9]{8}$")]
Key = tuple[str, int]


class Strict(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True)


class Exact(Strict):
    model_config = ConfigDict(extra="forbid")


class Loose(BaseModel):
    model_config = ConfigDict(strict=True, extra="allow")


class User(Strict):
    id: str
    name: str


class Player(Strict):
    user: User | None = None
    rating: int | None = None


class Players(Strict):
    white: Player
    black: Player


class Clock(Strict):
    initial: int
    increment: int


class Game(Strict):
    id: GameId
    variant: str
    status: str
    createdAt: int
    players: Players
    winner: str | None = None
    clock: Clock | None = None
    moves: str
    pgn: str

    def bots(self) -> dict[chess.Color, str]:
        names = {account.casefold(): account for account in ACCOUNTS}
        sides = ((chess.WHITE, self.players.white), (chess.BLACK, self.players.black))
        return {
            color: names[side.user.id]
            for color, side in sides
            if side.user and side.user.id in names
        }

    def skip_reason(self) -> str | None:
        if self.variant != "standard":
            return f"variant {self.variant}"
        if self.clock is None:
            return "no clock"
        return None

    def nodes(self) -> list[chess.pgn.ChildNode]:
        game = chess.pgn.read_game(io.StringIO(self.pgn))
        if game is None or game.errors:
            raise ValueError(f"{self.id}: unreadable PGN")
        if game.headers.get("GameId") != self.id:
            raise ValueError(f"{self.id}: the PGN has another GameId")
        nodes = list(game.mainline())
        if [node.san() for node in nodes] != self.moves.split():
            raise ValueError(f"{self.id}: the PGN and the move list differ")
        return nodes

    def score(self, color: chess.Color) -> float:
        if self.winner is None:
            return 0.5
        return float(self.winner == chess.COLOR_NAMES[color])

    def ratings(self, color: chess.Color) -> tuple[int, int] | None:
        white, black = self.players.white.rating, self.players.black.rating
        if white is None or black is None:
            return None
        return (white, black) if color else (black, white)


class Finding(Exact):
    account: str
    game_id: GameId
    ply: int
    move: str
    local_date: str
    pre_fen: str
    report: str


class Recheck(Exact):
    closed: bool
    status: str
    build: str
    evidence: str
    replayed: list[str]
    replayed_with_quarter_time: list[str]
    rechecked_on: str


class Closure(Recheck):
    closed_reason: str
    closed_on: str
    closed_build: str


class Hypothesis(Loose):
    game_id: GameId | None = None
    ply: int | None = None
    closed: bool | None = None

    @classmethod
    def new(cls, finding: Finding) -> Self:
        return cls.model_validate(dict(finding))

    def update(self, recheck: Recheck) -> None:
        for name, content in recheck:
            setattr(self, name, content)

    def key(self) -> Key | None:
        return None if self.game_id is None or self.ply is None else (self.game_id, self.ply)


class AccountState(Loose):
    last_successful_search_date: datetime.date
    analyzed_game_ids: list[GameId]
    reports: list[str]


class State(Loose):
    last_successful_search_date: datetime.date
    analyzed_game_ids: list[GameId]
    reports: list[str]
    accounts: dict[str, AccountState]
    hypotheses: list[Hypothesis]
    closed_positions: list[Annotated[str, StringConstraints(pattern=r"^[A-Za-z0-9]{8}#[0-9]+$")]]

    @model_validator(mode="after")
    def consistent(self) -> Self:
        analyzed = {game for account in self.accounts.values() for game in account.analyzed_game_ids}
        if analyzed != set(self.analyzed_game_ids):
            raise ValueError("analyzed_game_ids does not match the accounts")
        closed = set(self.closed_positions)
        for entry in self.hypotheses:
            if key := entry.key():
                if (label(key) in closed) != bool(entry.closed):
                    raise ValueError(f"{label(key)}: closed flag and closed_positions disagree")
        return self

    def account(self, name: str) -> AccountState:
        return self.accounts.get(name) or AccountState(
            last_successful_search_date=self.last_successful_search_date, analyzed_game_ids=[], reports=[]
        )

    def open_keys(self) -> list[Key]:
        return sorted({key for entry in self.hypotheses if not entry.closed and (key := entry.key())})


class Overview(Loose):
    last_successful_search_date: datetime.date
    analyzed_game_ids: list[GameId]
    closed_positions: list[str] = Field(default_factory=list[str])


class Line(Exact):
    move: str
    san: str
    value: int
    depth: int
    pv: str


class Judged(Exact):
    game: GameId
    ply: int
    san: str
    fen: str
    pieces: int
    clock: float
    best: Line
    played: Line

    def key(self) -> Key:
        return self.game, self.ply

    def loss(self) -> int:
        return max(0, self.best.value - self.played.value)


class Environment(Exact):
    image: str
    image_id: str
    engine: str
    commits_after_release: int
    stockfish: str
    tables: int
    engine_table_hits: int
    stockfish_table_hits: int


class Replay(Exact):
    game: GameId
    ply: int
    known: bool
    best: Line
    played: Line
    choices: list[Line]
    quick_choices: list[Line]

    def key(self) -> Key:
        return self.game, self.ply

    def all_choices(self) -> list[Line]:
        return [*self.choices, *self.quick_choices]

    def bad(self) -> int:
        return sum(is_mistake(self.best, choice) for choice in self.all_choices())

    def closed_reason(self) -> str | None:
        if self.bad():
            return None
        if self.best.value <= -DECIDED:
            return "already lost"
        if self.played.value >= DECIDED:
            return "still winning after the played move"
        if not is_mistake(self.best, self.played):
            return "below 150 cp when searched deeper"
        return "current build no longer makes a mistake here"


class Run(Exact):
    id: str
    date: datetime.date
    state_sha256: str
    since: dict[str, datetime.date]
    fetched: dict[str, list[GameId]]
    new: dict[str, list[GameId]]


GAMES = TypeAdapter(list[Game])
JUDGED = TypeAdapter(list[Judged])
REPLAYS = TypeAdapter(list[Replay])


def is_mistake(best: Line, played: Line, threshold: int = MISTAKE, decided: int = DECIDED) -> bool:
    return (
        best.value - played.value >= threshold
        and best.value > -decided
        and played.value < decided
    )


def label(key: Key) -> str:
    return f"{key[0]}#{key[1]}"


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(text, encoding="utf-8")
    temporary.replace(path)


def command(*args: str) -> str:
    done = subprocess.run(args, capture_output=True, text=True)
    if done.returncode:
        raise ValueError(f"{' '.join(args[:3])} failed: {done.stderr.strip()}")
    return done.stdout.strip()


def load_state(path: Path = STATE) -> State:
    return State.model_validate_json(path.read_text())


def dump_state(state: State) -> str:
    return state.model_dump_json(indent=1, exclude_unset=True)


def adopt_newest_state(here: Path, others: list[Path]) -> str:
    found = {path: Overview.model_validate_json(path.read_text()) for path in [here, *others] if path.exists()}
    if not found:
        raise ValueError("no analysis/state.json in any worktree; restore one before you continue")
    newest = max(
        found,
        key=lambda path: (
            found[path].last_successful_search_date,
            len(found[path].analyzed_game_ids),
            len(found[path].closed_positions),
            path == here,
        ),
    )
    best = found[newest]
    for path, state in found.items():
        games = set(state.analyzed_game_ids) - set(best.analyzed_game_ids)
        closed = set(state.closed_positions) - set(best.closed_positions)
        if games or closed:
            raise ValueError(
                f"{path} has {len(games)} games and {len(closed)} closed positions "
                f"that the newest state, {newest}, lacks; merge them first"
            )
    if newest == here:
        return f"tracker: {here}"
    load_state(newest)
    if here.exists():
        write(here.with_name(f"state-replaced-{digest(here)[:12]}.json"), here.read_text())
    write(here, newest.read_text())
    return f"tracker: copied the newer one from {newest}"


def worktree_states() -> list[Path]:
    lines = command("git", "worktree", "list", "--porcelain").splitlines()
    roots = [Path(line.removeprefix("worktree ")) for line in lines if line.startswith("worktree ")]
    return [root / STATE for root in roots if root.resolve() != Path.cwd().resolve()]
