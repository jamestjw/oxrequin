import json
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from datetime import datetime
from typing import Annotated, Literal, Self

from pydantic import (
    AwareDatetime,
    BaseModel,
    BeforeValidator,
    ConfigDict,
    PlainSerializer,
    TypeAdapter,
)

type Side = Literal["baseline", "candidate"]
type Preset = Literal["smoke", "stc", "ltc", "depth"]
type Sprt = Literal["gain", "non-regression"]


@dataclass(frozen=True, kw_only=True)
class Sides[T]:
    baseline: T
    candidate: T

    def __iter__(self) -> Iterator[tuple[Side, T]]:
        yield "baseline", self.baseline
        yield "candidate", self.candidate

    def map[R](self, change: Callable[[T], R]) -> "Sides[R]":
        return Sides(baseline=change(self.baseline), candidate=change(self.candidate))


class Strict(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True)

    def to_json(self, indent: int | None = 2) -> str:
        return json.dumps(
            self.model_dump(mode="json", exclude_unset=True), indent=indent
        )


class Record(Strict):
    model_config = ConfigDict(extra="forbid")


@dataclass(frozen=True, kw_only=True)
class Score:
    kind: Literal["cp", "mate"]
    value: int

    @classmethod
    def parse(cls, text: str) -> Self:
        kind, value = text.split()
        if kind != "cp" and kind != "mate":
            raise ValueError(f"unknown score: {text}")
        return cls(kind=kind, value=int(value))

    def __str__(self) -> str:
        return f"{self.kind} {self.value}"


def read_score(score: Score | str) -> Score:
    return Score.parse(score) if isinstance(score, str) else score


class Iteration(Record):
    depth: int
    seldepth: int | None
    nodes: int
    cpu_ms: float
    score: Annotated[Score, BeforeValidator(read_score), PlainSerializer(str)]
    pv: list[str]
    past_threefold: bool
    hit: bool


class Search(Record):
    best: str
    solved: bool
    first: Iteration | None
    max_seldepth: int | None
    stable: Iteration | None
    iterations: list[Iteration]


class TacticalResult(Record):
    position: str
    expected: list[str]
    baseline: Search
    candidate: Search


class Effort(Record):
    nodes: int
    cpu_ms: float


class TacticalSummary(Record):
    limit: str
    positions: int
    solved: Sides[int]
    common_solves: int
    to_stable: Sides[Effort]
    gains: list[str]
    regressions: list[str]
    past_threefold: Sides[list[str]] | None = None


class TacticalReport(Record):
    summary: TacticalSummary
    cases: dict[str, TacticalResult]


class Timing(Record):
    median_seconds: float
    samples: list[float]
    nodes: int


class Statistics(Strict):
    wins: int
    losses: int
    draws: int
    penta_WW: int
    penta_WD: int
    penta_WL: int
    penta_DD: int
    penta_LD: int
    penta_LL: int


class PendingMatch(Record):
    status: Literal["pending"]


class UnscoredMatch(Record):
    status: str
    resumable: bool


class ScoredMatch(Statistics, UnscoredMatch):
    pass


type Created = Annotated[AwareDatetime, PlainSerializer(datetime.isoformat)]


class Report(Strict):
    model_config = ConfigDict(extra="allow")

    created: Created
    commits: Sides[str]
    preset: Preset
    sprt: Sprt | None = None
    suite: str = "all"
    tests: Literal["passed"]
    perft_depth: int
    benchmark: Sides[Timing]
    tactics: TacticalSummary
    match: PendingMatch | ScoredMatch | UnscoredMatch


class Manifest(Strict):
    created: Created
    commits: Sides[str]
    preset: Preset
    book: str | None = None
    host: str
    architecture: str
    cpus: int | None
    ocamlopt: str
    dune: str
    fastchess: str
    fastchess_sha256: str
    sha256: dict[str, str]
    network_blake2b: str | None = None
    options: list[str]


class TournamentFinished(Strict):
    event: Literal["tournament_finished"]
    reason: str
    resumable: bool


class FastchessState(Strict):
    stats: dict[str, Statistics] = {}


CHECKPOINT = TypeAdapter(dict[str, str])
