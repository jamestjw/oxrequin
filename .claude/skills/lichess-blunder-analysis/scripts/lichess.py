import datetime
import os
import urllib.request
from http.client import HTTPResponse

from models import Game

API = "https://lichess.org/api/games"
FIELDS = "pgnInJson=true&clocks=true&evals=false&opening=true"


def request(url: str, body: str | None = None) -> str:
    token = os.environ.get("LICHESS_TOKEN")
    if not token:
        raise ValueError("LICHESS_TOKEN is not set; request it with the private secret prompt")
    call = urllib.request.Request(
        url,
        data=None if body is None else body.encode(),
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/x-ndjson",
            "Content-Type": "text/plain",
        },
    )
    with urllib.request.urlopen(call, timeout=300) as response:
        if not isinstance(response, HTTPResponse):
            raise ValueError("Lichess did not answer over HTTP")
        if response.status != 200:
            raise ValueError(f"Lichess answered HTTP {response.status}")
        return response.read().decode()


def parse(raw: str) -> list[Game]:
    games = [Game.model_validate_json(line) for line in raw.splitlines() if line.strip()]
    if len({game.id for game in games}) != len(games):
        raise ValueError("Lichess returned a game twice")
    for game in games:
        if game.status in ("created", "started"):
            raise ValueError(f"{game.id} is not finished")
        if game.skip_reason() is None:
            game.nodes()
    return games


def milliseconds(day: datetime.date) -> int:
    midnight = datetime.datetime.combine(day, datetime.time()).astimezone()
    return int(midnight.timestamp() * 1000)


def parse_account(raw: str, account: str, since: datetime.date) -> list[Game]:
    games = parse(raw)
    for game in games:
        if account not in game.bots().values():
            raise ValueError(f"{account} did not play {game.id}")
        if game.createdAt < milliseconds(since):
            raise ValueError(f"{game.id} is older than requested")
    return games


def fetch_account(account: str, since: datetime.date) -> str:
    return request(f"{API}/user/{account}?since={milliseconds(since)}&{FIELDS}")


def parse_ids(raw: str, ids: list[str]) -> list[Game]:
    games = parse(raw)
    if {game.id for game in games} != set(ids):
        raise ValueError("Lichess did not return exactly the requested games")
    return games


def fetch_ids(ids: list[str]) -> str:
    chunks = [ids[start : start + 300] for start in range(0, len(ids), 300)]
    return "".join(request(f"{API}/export/_ids?{FIELDS}", ",".join(chunk)) for chunk in chunks)
