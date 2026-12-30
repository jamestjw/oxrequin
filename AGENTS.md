# Instructions for agents

OxRequin is a chess engine written in OxCaml. These pages describe it:

- [README.md](README.md): how to build, test, and run the engine
- [SEARCH_FLOW.md](SEARCH_FLOW.md): how the search works
- [SEARCH_PERF.md](SEARCH_PERF.md): how to measure speed and strength
- [EXPERIMENTS.md](EXPERIMENTS.md): what we tried and how it went

## Record every experiment

Follow these steps for every change that tries to make the engine stronger or faster.
They cover the search, the evaluation, the networks, and time control.

1. Before you start or queue an experiment, search `EXPERIMENTS.md` and the open pull
   requests for the idea.
2. If someone already tried the idea, say what is different now. If nothing is
   different, pick another idea.
3. When the experiment ends, add the result to `EXPERIMENTS.md`. Include experiments
   that failed, were inconclusive, or stopped early.
4. If you open a pull request for the change, put the log entry in the same pull request.
   Only open one for a change that gave a positive result. Never open a pull request
   that only holds failed experiments. Keep those log entries in your worktree and add
   them to the next pull request for a change that worked.

Do not add a page or a script to the repository for one experiment. Put the result in the log,
and keep a script that you run once under `analysis/`. When you replace a network or a tool,
delete the pages and scripts that only the old one needed.

An experiment is finished when its result is in the log. Notes under `analysis/` do not
count, because Git ignores that folder.
