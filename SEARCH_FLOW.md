# From `go` to `bestmove`

Start at [`iterative_deepening`](lib/search.ml) to see what the engine
does at each depth. To follow a command from the terminal, start at
[`Uci.dispatch`](lib/uci.ml).

## One search request

```mermaid
flowchart TD
    Go["Uci.dispatch: go"] --> Thread["Start a thread for Uci.handle_go"]
    Thread --> Setup["Search.get_best_move: generate legal root moves"]
    Setup -->|No moves| None["Return 0000"]
    Setup -->|Moves| Filter["Keep the best tablebase moves if available"]
    Filter --> Pool["Search_pool.run"]
    Pool -->|One worker| Main["run_main → run_worker Main"]
    Pool -->|Multiple workers| Job["start_job: publish the job and wake helpers"]
    Job --> Main
    Job --> Helpers["run_helper → run_worker Helper"]
    Main -->|Each completed depth| Info["on_info → UCI info"]
    Helpers -->|Counters| Progress["Atomic snapshots"]
    Progress -.-> Info
    Main -->|Returns a move| Cancel["Set cancel"]
    Cancel -->|Multiple workers| Wait["Wait for all helpers to finish"]
    Helpers -->|finish_worker| Wait
    Wait --> Best["Uci.handle_go sends bestmove"]
    Cancel -->|One worker| Best
    None --> Best
```

[`Uci.run`](lib/uci.ml) keeps reading commands while
[`handle_go`](lib/uci.ml) computes the time budget and calls
[`get_best_move`](lib/search.ml). This lets `isready` respond immediately
and `stop` set the cancellation flag. With one thread,
[`Search_pool.run`](lib/search_pool.ml) calls `run_main ()` directly.

With `Threads = 4`, one pool **job** covers the whole search. The main
worker and three helpers each run [`run_worker`](lib/search.ml) on the
same position. Each advances through depths independently. The main worker
can be at depth 5 while a helper is at depth 4.

[`start_job`](lib/search_pool.ml) stores the `run_helper` callback
from `get_best_move`. For example, `job.run_helper 2` runs the search on
helper 2 and publishes its counters to `helper_progress.(1)`.

| Lifetime | What to look for |
| --- | --- |
| Between moves | [`worker_loop`](lib/search_pool.ml) sleeps in `await_job`. `pool.ready` wakes it to check `pool.command`. `last_generation` prevents a second run of the same job. |
| One `go` | [`search`](lib/search.ml) holds the root moves, limits, cancellation flag, helper progress slots and a reference to the shared transposition table (TT). The TT itself survives between moves, and so do each worker's move history and the shared evaluation corrections. |
| One worker in that search | [`worker`](lib/search.ml) owns its counters, killer moves and a reference to its own move history. Workers never share a move history, but they all update the same evaluation corrections. A helper publishes snapshots after each depth and every 2,048 search ticks from depth 2 onward. |
| End of the job | [`finish_worker`](lib/search_pool.ml) decrements `remaining`. The last helper signals `pool.finished`. The pool returns the main result or re-raises a saved exception after cleanup. |

## One iteration of `iterative_deepening`

An iteration completes one depth. An **attempt** searches that depth with
one score window. The engine may need two attempts to finish an iteration.

```mermaid
flowchart TD
    Depth["search_depth: pick a score window"] --> First["search_root: search the first move"]
    First --> More{"More root moves?"}
    More -->|Yes| Probe["Probe the next move against the best score"]
    Probe --> Wider{"Beats best and room for a wider window?"}
    Wider -->|Yes| Again["Re-search this move with a wider window"]
    Again --> Keep["Keep the better move and record the score"]
    Wider -->|No| Keep
    Keep --> More
    More -->|No| Failed{"Outside or on an aspiration bound?"}
    Failed -->|Yes| Retry["Retry the same depth with the full window"]
    Retry --> First
    Failed -->|No| Report["report_depth and save best_so_far"]
    Report --> Stop{"should_stop?"}
    Stop -->|Yes| Return["Return the completed move"]
    Stop -->|No| Sort["order_root_moves and increase depth"]
    Sort --> Depth
```

### Follow depth 3 from the starting position

This example uses classical evaluation, a fresh hash table, and one worker.
Run the [local build](README.md#build-the-engine-locally) from the repository root:

```sh
printf 'position startpos\ngo depth 3\nquit\n' | env -u OXREQUIN_EVAL_FILE _build/default/bin/main.exe
```

1. **Choose a window.** Depth 1 used the full score range. Depth 2 finished
   at `score cp 11` with `e2e4` first. For depth 3,
   [`search_depth`](lib/search.ml) sets `alpha` and `beta` 120 internal units
   below and above the previous score. The [UCI output](lib/uci.ml) converts
   scores to centipawns only for display. The main worker advances the TT
   age at the start of each attempt, separate from the pool's job number.
2. **Score the first move.** [`search_root`](lib/search.ml) plays `e2e4`
   before calling [`pv_search`](lib/search.ml). That spends one ply,
   leaving `depth - 1 = 2`. Black is now to move, so the child gets the
   reversed, negated window `[-beta, -alpha]`. Negating the returned score gives
   White's score. At the depth limit, [`qsearch`](lib/search.ml) searches
   captures and other tactical moves before it returns a score.
3. **Challenge the leader.** `search_root` probes each remaining move with the
   narrow window `[best_score, best_score + 1]`. The probe shows whether the
   move can beat the leader. If it can and `beta - best_score > 1`,
   `search_root` searches the move again with a wider window. Ties keep the
   earlier move. Here, `e2e4` keeps the lead.

   From depth 3, quiet moves late in the list can get a shallower probe first.
   [`late_move_reduction`](lib/search.ml) decides how many plies to skip. If
   the shallower probe beats the leader, `search_root` probes the move again at
   full depth.
4. **Accept or retry.** The best score, reported as `score cp 30`, falls inside the window.
   A score at or beyond either bound would repeat **all root moves** at
   depth 3 in the original order with the full window. Both attempts count
   toward nodes, but only the completed depth produces an `info` line.
5. **Report and decide.** [`report_depth`](lib/search.ml) uses the main
   worker's move and follows cached replies to build the principal variation:
   `e2e4 d7d5 b1c3`. The search ends with `bestmove e2e4 ponder d7d5`.
   With more depth available, a stable sort puts higher scores first for
   the next iteration.

### What if time runs out?

Depth 1 always finishes. Between depths, [`should_stop`](lib/search.ml)
checks the depth cap, resolved mate and cancellation. Only the main worker
applies the [soft time limit](UCI.md#search-limits). During deeper searches,
[`Stop.tick`](lib/search.ml) checks cancellation and the hard deadline
every 2,048 ticks. An interruption returns `best_so_far` from the last
completed depth, even if it happens during a retry.

After `go ponder`, both time limits wait for `ponderhit`. If the soft limit passes
first, the main worker moves its deadline into the past, so the next check after
`ponderhit` stops the search.
