---
name: lichess-blunder-analysis
description: Analyze OxRequin's Lichess bot games for candidate blunders, compare positions with Stockfish, and investigate likely engine shortcomings. Use whenever asked to fetch or review the bot's recent games, identify mistakes, compare engine evaluations, or continue a previous game-analysis session.
---

# Lichess blunder analysis

Work from the OxRequin repository root. The bot account is `babysharkdoodoodoo`.

## Persistent local progress

Keep all fetched games, reports, and progress under the git-ignored `analysis/` directory. Never store API tokens there. `LICHESS_TOKEN` is read from the environment and must never be printed, copied into a command transcript, or written to disk.

Maintain `analysis/state.json` with:

- `last_successful_search_date`: local calendar date through which games were completely fetched and analyzed, formatted `YYYY-MM-DD`
- `account`: Lichess username
- `analyzed_game_ids`: game IDs already included in reports
- `reports`: relative paths to completed reports
- `hypotheses`: hypotheses investigated, evidence, experiment status, and outcomes

Write progress atomically. Advance the date only after fetching and analysis complete successfully. Deduplicate by Lichess game ID so retries do not duplicate findings.

For the first run, analyze games played on the current local calendar date. On later runs, fetch from the last successful search date, inclusive, through today; deduplication makes the inclusive boundary safe. Ask for the user's timezone only if it cannot be determined from the environment. Query `UTCDate`/`UTCTime` or use explicit `since`/`until` timestamps to select local-day games correctly.

## Fetch games

Use `GET https://lichess.org/api/games/user/babysharkdoodoodoo` with PGN output and date bounds. This endpoint requires OAuth authentication; a personal access token with no optional scopes is sufficient. If `LICHESS_TOKEN` is absent, ask the user to provide it using the private secret prompt; never ask them to paste it in chat. Send it only in the HTTP Authorization header.

Save the response under `analysis/games/`. Confirm the HTTP status, date range, and returned game count before proceeding. Keep raw fetched data so analysis can be reproduced.

## Find candidate blunders

Use Stockfish as the stronger reference engine and OxRequin built from the current checkout. Confirm both executable paths and record their versions or build identity. Build OxRequin with `opam exec --switch=5.4.0+ox -- dune build --profile release` when that switch is available. Replay each standard-chess PGN from its initial position. Skip unsupported variants and report them.

Use the bundled `scripts/analyze_pgn.py` to replay games and obtain paired UCI evaluations. Run it through `uv run --no-project --with python-chess python .claude/skills/lichess-blunder-analysis/scripts/analyze_pgn.py analysis/games/<date>.pgn --stockfish "$(command -v stockfish)" --engine _build/default/bin/main.exe --depth 8 --threshold-cp 150` so Python dependencies stay out of the repository and system Python. Save its JSON output under `analysis/reports/`. Analyze the position immediately before and after each bot move with Stockfish at the same recorded search limit. Convert both scores to the bot player's perspective, accounting for side to move and mate scores. A candidate is a drop of at least 150 centipawns by default; accept a user-specified threshold instead. Do not call a candidate a confirmed blunder based on a single shallow evaluation.

For every candidate, record game URL and ID, local date, ply and SAN move, pre- and post-move FEN, Stockfish scores and search limit, and the OxRequin score on the same post-move FEN and limit. When useful, also record the engines' pre-move scores. Keep score perspective consistent and state how mate scores are represented. On current `main`, OxRequin converts internal values to UCI centipawns with `score * 100 / pawn_value`; verify the checked-out code and binary before comparing because older revisions may emit raw internal values. Do not apply that conversion twice. Avoid treating differing search depths, score perspectives, or forced mates as comparable centipawn values.

If an engine is unavailable or a position cannot be evaluated, report the gap and do not invent scores or silently omit the position.

## Investigate and report

Save a dated Markdown report under `analysis/reports/`. Separate observations from hypotheses. For each candidate:

1. Summarize the position, played move, reference best line, and evaluation swing.
2. Compare OxRequin and Stockfish on the same position using recorded limits.
3. Inspect the relevant search and evaluation code before proposing a cause. Distinguish likely evaluation weakness from search horizon, move ordering, pruning, time-control, or tactical oversight.
4. State a falsifiable hypothesis, supporting and contrary evidence, and one small next experiment. Do not present a causal explanation as proven until an experiment supports it.
5. Update the persistent hypothesis record with the finding and experiment status.

Summarize games fetched, candidates, skipped/failed analyses, engine settings, and the next step. A run with no candidates is still a successful run and should advance progress after the report is saved.

## First-run validation

Before considering the workflow established, verify that the date filter selects only the requested local-day games, duplicate IDs are excluded on rerun, scores are from the bot's perspective, and progress advances only after a successful report. Do not modify engine evaluation or search code as part of game triage without a separate request.
