---
name: lichess-blunder-analysis
description: Analyze OxRequin's Lichess bot games for blunders on all three bot accounts, replay them on the current release, close the ones that no longer matter, and turn the rest into experiment ideas. Use whenever asked to fetch or review the bots' recent games, look for blunders or mistakes, explain why the bots lose, find engine weaknesses or new experiment ideas from real games, recheck old blunder positions, or continue a previous game analysis.
---

# Lichess blunder analysis

Run every command from the root of an OxRequin worktree. The bots play as `babysharkdoodoodoo`, `RequinIsBack`, and `LeaMoreau`.

One script does the fetching, scoring, replaying, and bookkeeping. Your work is to explain the results and suggest experiments. Don't write your own code for a step the script covers. Earlier one-off code reported no games for an account that had 49, and errors like that look like valid results.

## 1. Run the analysis

```sh
uv run --no-project .claude/skills/lichess-blunder-analysis/scripts/blunders.py analyze
```

To see the last search dates, the open positions, and any unfinished run without starting anything, use `status` in place of `analyze`.

Run it in the background. About 100 games take 20 to 30 minutes on four cores. It needs `docker`, `stockfish`, and `LICHESS_TOKEN`. If the token is missing, request it with the private secret prompt, then pass it to the command through the environment. Never ask for it in chat, print it, or write it to disk.

The script does these steps in order:

1. Finds the newest `analysis/state.json` in any worktree and copies it here. This file is the tracker of analyzed games and known positions.
2. Fetches every account, starting one day before its last search so that games in progress at that time are not missed. An account that is new to the tracker starts one day before the tracker's last search. Pass `--since` to go back further. It also fetches the games behind positions that are still open.
3. Pulls the latest release image, which is the engine the bots run. It checks that the network loads, that every tablebase file is correct, and that both engines probe the tables.
4. Scores each bot move with Stockfish at depth 14, then rechecks suspects at depth 20.
5. Replays confirmed mistakes and open positions on the release, with the bots' thread count. It plays each one three times with the clocks from the game and three times with a quarter of the time, because the bots' hardware may be slower than this machine. Stockfish judges each choice, and a position closes only if all six are fine.
6. Lists the new games where a bot had a tablebase win but did not win it. The other steps skip positions with five pieces or fewer, so this is the only check of those endings.
7. Writes `analysis/reports/<run>.md`.

You don't need to wait for a running engine match, because the script uses only the cores that no match has claimed. If every core is taken, it stops with an error.

If the script stops, read the error and fix the cause. Then run the same command again, and it resumes after the last finished step. Never edit a file under `analysis/runs/` or `analysis/state.json` to get past an error, because the checks exist to keep wrong results out of the tracker. If a check itself is wrong, fix the script and its tests.

Three errors need a decision:

- **No games returned for an account:** open its Lichess page. Pass `--allow-empty <account>` only if it really played no games.
- **Trackers diverged:** two worktrees each hold results that the other lacks. Show the user which ones before you merge them.
- **Tracker changed since the run started:** find out what changed it. If another run finished, that's fine. If it was an accident, restore the tracker first. Then delete the run folder and its report, and start again. Save any notes you want to reuse.

## 2. Explain the results

Read the report. It lists the results, the error rates, the tablebase wins that were not won, and the positions that the release still gets wrong. Replace its two `TODO` lines.

**What the mistakes have in common.** Look for patterns across positions, because one position rarely justifies a change. Read the search and evaluation code before you name a cause. Say whether each claim is measured, inferred, or a guess. Check a suspected cause with a small test where you can. For example, search the position deeper to separate a search problem from an evaluation problem.

**Experiment ideas.** For each idea, give the change, the evidence from this report, and the result that would prove it wrong. Before you list one:

- Search `EXPERIMENTS.md` and the open pull requests. Drop the idea if someone already tried it, unless you can say what is different now.
- Ask whether another thread owns that part of the engine.
- Check how a strong open-source engine, such as Stockfish, handles the same thing.

It's fine to report no new ideas. Don't change the engine during this analysis unless the user asks.

## 3. Save the progress

```sh
uv run --no-project .claude/skills/lichess-blunder-analysis/scripts/blunders.py finish
```

This is the only step that updates the tracker. It refuses to run if a step is incomplete, the report still has a `TODO`, or the tracker changed since the run started. It keeps a copy of the old tracker in the run folder.

Closed positions stay closed. Never replay or report them again.

Then tell the user, in this order: the experiment ideas, the results for each account, any tablebase wins that were not won, how many positions were closed and how many remain open, and anything skipped. Link the report.

## Changing the scripts

The scripts read all JSON through strict types. Keep it that way, and run both checks after every change:

```sh
cd .claude/skills/lichess-blunder-analysis/scripts
uv run --no-project --with 'pydantic==2.*' --with 'chess==1.*' --with pytest --with pyright pyright
uv run --no-project --with 'pydantic==2.*' --with 'chess==1.*' --with pytest pytest -q
```
