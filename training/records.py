import hashlib
from collections.abc import Iterable, Iterator
from pathlib import Path
from typing import Literal, NamedTuple, Self

from pydantic import BaseModel, ConfigDict, FiniteFloat, TypeAdapter
from pydantic.dataclasses import dataclass

type Split = Literal["train", "validation", "test"]

STRICT = ConfigDict(strict=True, extra="forbid")


class Record(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")


@dataclass(frozen=True, kw_only=True, slots=True, config=STRICT)
class Row:
    game: str
    fen: str
    split: Split
    cp: int
    depth: int
    nodes: int
    bestmove: str
    classical_cp: FiniteFloat


ROW = TypeAdapter(Row)


def read_rows(path: Path) -> Iterator[Row]:
    with path.open("rb") as stream:
        for line in stream:
            yield ROW.validate_json(line)


class Sample(NamedTuple):
    fen: str
    score: int

    @classmethod
    def parse(cls, line: str) -> Self:
        fen, score = line.rstrip("\n").split("\t")
        return cls(fen=fen, score=int(score))


def read_samples(path: Path) -> list[Sample]:
    with path.open() as stream:
        return [Sample.parse(line) for line in stream]


def write_samples(path: Path, samples: Iterable[Sample]) -> None:
    with path.open("x") as stream:
        for sample in samples:
            print(sample.fen, sample.score, sep="\t", file=stream)


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()
