import argparse
import json
import subprocess
from pathlib import Path

FIXTURES = Path(__file__).resolve().parents[1] / "test/fixtures"


def load(suite):
    import chess

    cases = {}
    path = FIXTURES / "tactics.epd" if suite == "all" else Path(suite)
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        board, ops = chess.Board.from_epd(line)
        name = ops.get("id", f"{path.stem}:{number}")
        if not board.is_valid() or not ops.get("bm") or name in cases:
            raise ValueError(f"{path}:{number}: need valid position, bm and unique id")
        if "history" in ops:
            replay = chess.Board()
            for move in ops["history"].split():
                replay.push_uci(move)
            if replay.epd() != board.epd():
                raise ValueError(f"{path}:{number}: history does not reach position")
            board = replay
        cases[name] = (board, [move.uci() for move in ops["bm"]])
    if not cases:
        raise ValueError(f"Empty suite: {path}")
    return cases


def iteration(fields, board, expected):
    def value(key):
        return int(fields[fields.index(key) + 1])

    pv = fields[fields.index("pv") + 1 :]
    pos = board.copy()
    past_draw = False
    for move in pv:
        if pos.is_repetition(3):
            past_draw = True
        pos.push_uci(move)
    score = fields.index("score") + 1
    nodes = value("nodes")
    return {
        "depth": value("depth"),
        "seldepth": value("seldepth") if "seldepth" in fields else None,
        "nodes": nodes,
        "cpu_ms": 1000 * nodes / value("nps"),
        "score": " ".join(fields[score : score + 2]),
        "pv": pv,
        "past_threefold": past_draw,
        "hit": pv[0] in expected,
    }


def parse(text, board, expected, depth):
    rows = []
    best = None
    for line in text.splitlines():
        fields = line.split()
        if line.startswith("bestmove "):
            best = fields[1]
        elif line.startswith("info depth "):
            rows.append(iteration(fields, board, expected))
        elif line.startswith("info string"):
            raise ValueError(line)
    if not rows or best != rows[-1]["pv"][0]:
        raise ValueError(f"Missing or inconsistent search result: {text}")
    if (
        depth
        and rows[-1]["depth"] != depth
        and not rows[-1]["score"].startswith("mate ")
    ):
        raise ValueError(f"Incomplete search: {text}")
    first = next((row for row in rows if row["hit"]), None)
    stable = None
    for row in reversed(rows):
        if not row["hit"]:
            break
        stable = row
    maximum = max(
        (r["seldepth"] for r in rows if r["seldepth"] is not None), default=None
    )
    return {
        "best": best,
        "solved": best in expected,
        "first": first,
        "max_seldepth": maximum,
        "stable": stable,
        "iterations": rows,
    }


def compare(directory, cases, depth, movetime, *, candidate_net=None, env=None):
    if not movetime and depth is None:
        depth = 7
    limit = f"movetime {movetime}" if movetime else f"depth {depth}"
    results = {}
    totals = {"baseline": 0, "candidate": 0}
    gains, losses = [], []
    for name, (board, expected) in cases.items():
        position = "position fen " + board.root().fen(en_passant="fen")
        if board.move_stack:
            position += " moves " + " ".join(m.uci() for m in board.move_stack)
        case = {"position": position, "expected": expected}
        for label in totals:
            command = [directory.resolve() / label]
            if candidate_net and label == "candidate":
                command.extend(["--eval-file", candidate_net])
            text = subprocess.check_output(
                command,
                env=env,
                input=f"{position}\ngo {limit}\nquit\n",
                text=True,
                timeout=300 + (movetime or 0) / 1000,
            )
            case[label] = parse(text, board, expected, depth)
            totals[label] += case[label]["solved"]
        old, new = case["baseline"], case["candidate"]
        if old["solved"] != new["solved"]:
            (gains if new["solved"] else losses).append(name)
        results[name] = case
        print(
            name,
            *(
                f"{r['best']} stable={r['stable']['depth'] if r['stable'] else '-'} nodes={r['iterations'][-1]['nodes']}"
                for r in (old, new)
            ),
            flush=True,
        )
    common = [
        case for case in results.values() if all(case[k]["solved"] for k in totals)
    ]
    effort = {
        k: {
            metric: sum(case[k]["stable"][metric] for case in common)
            for metric in ("nodes", "cpu_ms")
        }
        for k in totals
    }
    summary = {
        "limit": limit,
        "positions": len(cases),
        "solved": totals,
        "common_solves": len(common),
        "to_stable": effort,
        "gains": gains,
        "regressions": losses,
        "past_threefold": {
            k: [
                name
                for name, case in results.items()
                if any(row["past_threefold"] for row in case[k]["iterations"])
            ]
            for k in totals
        },
    }
    print(json.dumps(summary))
    (directory / "tactics.json").write_text(
        json.dumps({"summary": summary, "cases": results}, indent=2) + "\n"
    )
    return summary


def arguments(parser, positive):
    parser.add_argument("--suite", default="all", help="all or path to a bm EPD")
    limit = parser.add_mutually_exclusive_group()
    limit.add_argument("--depth", type=positive)
    limit.add_argument("--movetime", type=positive, help="milliseconds per position")


def main():
    import experiment

    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("--base", required=True)
    parser.add_argument("--candidate", default="HEAD")
    arguments(parser, experiment.positive)
    args = parser.parse_args()
    cases = load(args.suite)
    commits = {
        "baseline": experiment.resolve(args.base),
        "candidate": experiment.resolve(args.candidate),
    }
    args.directory.mkdir(parents=True)
    for label, commit in commits.items():
        experiment.build(commit, args.directory / label)
    (args.directory / "manifest.json").write_text(
        json.dumps({"commits": commits}, indent=2) + "\n"
    )
    compare(args.directory, cases, args.depth, args.movetime, env=experiment.engine_env())


if __name__ == "__main__":
    main()
