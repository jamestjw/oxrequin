import datetime
import json
from pathlib import Path

import chess
import chess.engine
import chess.syzygy
import pytest
from pydantic import ValidationError

import blunders
import endgames
import engines
import lichess
import report
from models import (
    ACCOUNTS,
    GAMES,
    RUNS,
    STATE,
    Environment,
    Game,
    Judged,
    Line,
    Replay,
    Run,
    State,
    adopt_newest_state,
    digest,
    dump_state,
    is_mistake,
    load_state,
    write,
)

SINCE = datetime.date(2026, 12, 27)
CREATED = lichess.milliseconds(datetime.date(2026, 12, 28))


def row(id: str = "abcd1234", **changes: object) -> dict[str, object]:
    return {
        "id": id,
        "variant": "standard",
        "status": "resign",
        "createdAt": CREATED,
        "players": {
            "white": {"user": {"id": "requinisback", "name": "RequinIsBack"}, "rating": 2200},
            "black": {"user": {"id": "other", "name": "Other"}, "rating": 2200},
        },
        "winner": "black",
        "clock": {"initial": 180, "increment": 2},
        "moves": "e4 e5 Nf3",
        "pgn": f'[GameId "{id}"]\n\n1. e4 {{ [%clk 0:03:00] }} e5 {{ [%clk 0:02:59] }} 2. Nf3 {{ [%clk 0:02:50] }} *',
    } | changes


def line(value: int, move: str = "e2e4") -> Line:
    return Line(move=move, san=move, value=value, depth=20, pv=move)


def state(games: list[str], entries: list[dict[str, object]], closed: list[str], day: str = "2026-12-27") -> str:
    nothing: list[str] = []
    accounts = {
        "babysharkdoodoodoo": {"last_successful_search_date": day, "analyzed_game_ids": nothing, "reports": nothing},
        "RequinIsBack": {"last_successful_search_date": day, "analyzed_game_ids": games, "reports": nothing},
    }
    return json.dumps(
        {
            "last_successful_search_date": day,
            "analyzed_game_ids": games,
            "reports": [],
            "accounts": accounts,
            "hypotheses": entries,
            "closed_positions": closed,
            "triage_rules": ["kept"],
        }
    )


def test_a_valid_game_is_accepted() -> None:
    [game] = lichess.parse_account(json.dumps(row()), "RequinIsBack", SINCE)
    assert game.bots() == {chess.WHITE: "RequinIsBack"}
    assert game.score(chess.WHITE) == 0


@pytest.mark.parametrize(
    "raw",
    [
        "<html>rate limited</html>",
        json.dumps(row())[:-20],
        json.dumps(row(id="game/abcd1234")),
        json.dumps({key: value for key, value in row().items() if key != "id"}),
        json.dumps(row(createdAt=str(CREATED))),
        json.dumps(row(createdAt=0)),
        json.dumps(row(status="started")),
        json.dumps(row(moves="e4 e5")),
        json.dumps(row(pgn='[GameId "zzzz9999"]\n\n1. e4 e5 2. Nf3 *')),
        json.dumps(row(pgn='[GameId "abcd1234"]\n\n1. e4 e5 2. Ke4 *')),
        json.dumps(row(players={"white": {}, "black": {}})),
        json.dumps(row()) + "\n" + json.dumps(row()),
    ],
)
def test_bad_responses_are_rejected(raw: str) -> None:
    with pytest.raises((ValidationError, ValueError)):
        lichess.parse_account(raw, "RequinIsBack", SINCE)


def test_a_missing_game_is_an_error() -> None:
    with pytest.raises(ValueError):
        lichess.parse_ids(json.dumps(row()), ["abcd1234", "efgh5678"])


def test_unsupported_games_are_skipped_with_a_reason() -> None:
    game = Game.model_validate(row(variant="chess960"))
    assert game.skip_reason() == "variant chess960"
    assert blunders.positions([game]) == []


def test_only_bot_moves_are_scanned_with_the_clock_before_the_move() -> None:
    game = Game.model_validate(row())
    found = blunders.positions([game])
    assert [node.san() for _, node in found] == ["e4", "Nf3"]
    assert [blunders.clocks(game, node) for _, node in found] == [(180.0, 180.0), (180.0, 179.0)]


def test_state_keeps_unknown_fields() -> None:
    text = state(["abcd1234"], [{"game_id": "abcd1234", "ply": 1, "closed": False, "note": "x"}], [])
    assert json.loads(dump_state(State.model_validate_json(text))) == json.loads(text)


@pytest.mark.parametrize(
    "text",
    [
        state([], [{"game_id": "abcd1234", "ply": 1, "closed": True}], []),
        state([], [{"game_id": "abcd1234", "ply": 1, "closed": False}], ["abcd1234#1"]),
        state(["not an id"], [], []),
    ],
)
def test_inconsistent_state_is_rejected(text: str) -> None:
    with pytest.raises(ValidationError):
        State.model_validate_json(text)


def test_an_account_new_to_the_tracker_is_added(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.chdir(tmp_path)
    write(STATE, state(["efgh5678"], [], []))
    assert load_state().account("LeaMoreau").last_successful_search_date == SINCE
    players = {"white": {"user": {"id": "leamoreau", "name": "LeaMoreau"}}, "black": {"user": {"id": "other", "name": "Other"}}}
    game = Game.model_validate(row(variant="chess960", players=players))
    new = {account: [game.id] if account == "LeaMoreau" else [] for account in ACCOUNTS}
    run = Run(
        id="run",
        date=datetime.date(2026, 12, 30),
        state_sha256=digest(STATE),
        since={account: SINCE for account in ACCOUNTS},
        fetched=new,
        new=new,
    )
    path = RUNS / run.id
    write(path / "run.json", run.model_dump_json())
    write(path / "games.json", GAMES.dump_json([game]).decode())
    write(path / "open-positions.ndjson", "")
    for stage in ("scan", "confirm", "replay"):
        write(path / f"{stage}.json", "[]")
    environment = Environment(
        image="image",
        image_id="id",
        engine="engine",
        commits_after_release=0,
        stockfish="stockfish",
        tables=145,
        engine_table_hits=1,
        stockfish_table_hits=1,
    )
    after = blunders.updated_state(blunders.Results(path), environment)
    assert set(after.accounts) == set(ACCOUNTS)
    assert after.account("LeaMoreau").analyzed_game_ids == [game.id]
    assert after.account("LeaMoreau").last_successful_search_date == run.date
    assert after.account("RequinIsBack").analyzed_game_ids == ["efgh5678"]


def test_the_newest_tracker_is_adopted_and_the_old_one_kept(tmp_path: Path) -> None:
    here, other = tmp_path / "here/state.json", tmp_path / "other/state.json"
    for path, text in ((here, state(["abcd1234"], [], [], "2026-12-20")), (other, state(["abcd1234", "efgh5678"], [], []))):
        path.parent.mkdir()
        path.write_text(text)
    adopt_newest_state(here, [other])
    assert here.read_text() == other.read_text()
    assert len(list(here.parent.glob("state-replaced-*.json"))) == 1


def test_diverged_trackers_stop_the_run(tmp_path: Path) -> None:
    here, other = tmp_path / "a.json", tmp_path / "b.json"
    here.write_text(state(["abcd1234"], [], []))
    other.write_text(state(["efgh5678", "ijkl9012"], [], []))
    with pytest.raises(ValueError, match="merge"):
        adopt_newest_state(here, [other])


def test_a_missed_mate_counts_as_a_mistake() -> None:
    assert engines.value(chess.engine.Mate(3)) == 9997
    assert engines.value(chess.engine.Mate(-3)) == -9997
    assert is_mistake(line(9997), line(100))
    assert not is_mistake(line(9997), line(600))
    assert not is_mistake(line(-500), line(-9997))


def test_a_position_closes_only_without_bad_replays() -> None:
    base = Replay(game="abcd1234", ply=1, known=True, best=line(0), played=line(-300), choices=[line(0)] * 3, quick_choices=[line(0)] * 3)
    assert base.closed_reason() == "current build no longer makes a mistake here"
    once = base.model_copy(update={"quick_choices": [line(0), line(0), line(-300)]})
    assert once.closed_reason() is None


def test_matches_on_other_cores_are_avoided(monkeypatch: pytest.MonkeyPatch) -> None:
    def pair(cpu: int) -> frozenset[int]:
        return frozenset({cpu % 2, cpu % 2 + 2})

    def available(_: int) -> set[int]:
        return {0, 1, 2, 3}

    monkeypatch.setattr(engines, "siblings", pair)
    monkeypatch.setattr(engines.os, "sched_getaffinity", available)
    monkeypatch.setattr(engines, "match_affinities", lambda: [{3}])
    assert engines.free_cores() == [frozenset({0, 2})]
    monkeypatch.setattr(engines, "match_affinities", lambda: [{0, 1}])
    with pytest.raises(ValueError, match="every core"):
        engines.free_cores()


def test_drift_counts_only_losses() -> None:
    game = Game.model_validate(row())
    scan = [
        Judged(game=game.id, ply=ply, san="x", fen="", pieces=32, clock=1.0, best=line(best), played=line(played))
        for ply, best, played in ((1, 0, -150), (3, -200, -210))
    ]
    assert "Of 1 losses" in report.drift({game.id: game}, scan)
    assert "1 had a move" in report.drift({game.id: game}, scan)


class FakeTables(chess.syzygy.Tablebase):
    def __init__(self, won_until: int) -> None:
        super().__init__()
        self.won_until = won_until

    def probe_wdl(self, board: chess.Board) -> int:
        if board.ply() > self.won_until:
            return 0
        return 2 if board.turn == chess.WHITE else -2


@pytest.mark.parametrize(
    ("won_until", "winner", "expected"),
    [
        (99, None, "repetition"),
        (4, None, "3.Ka2 gave the win away"),
        (0, None, None),
        (99, "white", None),
    ],
)
def test_a_tablebase_win_that_was_not_won_is_reported(won_until: int, winner: str | None, expected: str | None) -> None:
    moves = "Kxa2 Kd7 Kb2 Ke8 Ka2 Kd7 Kb2 Ke8 Ka2"
    pgn = f'[GameId "abcd1234"]\n[SetUp "1"]\n[FEN "4k3/8/8/8/8/8/r7/K6R w - - 5 1"]\n\n{moves} *'
    game = Game.model_validate(row(moves=moves, pgn=pgn, winner=winner, status="draw"))
    found = endgames.missed_win(game, chess.WHITE, FakeTables(won_until))
    assert (found.reason if found else None) == expected
    if found:
        assert (found.account, found.ply, found.ending) == ("RequinIsBack", 1, "KR v K")
        assert "KR v K" in "\n".join(report.missed_table([found]))
