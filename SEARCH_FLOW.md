# From `go` to `bestmove`

Start at [`iterative_deepening`](lib/search.ml#L823) to see what the engine
does at each depth. To follow a command from the terminal, start at
[`Uci.dispatch`](lib/uci.ml#L215).

## One search request

```mermaid
flowchart TD
    Go["Uci.dispatch: go"] --> Thread["Start a thread for Uci.handle_go"]
    Thread --> Setup["Search.get_best_move: generate legal root moves"]
    Setup -->|No moves| None["Return 0000"]
    Setup -->|Moves| Pool["Search_pool.run"]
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

[`Uci.run`](lib/uci.ml#L256) keeps reading commands while
[`handle_go`](lib/uci.ml#L125) computes the time budget and calls
[`get_best_move`](lib/search.ml#L842). This lets `isready` respond immediately
and `stop` set the cancellation flag. With one thread,
[`Search_pool.run`](lib/search_pool.ml#L140) calls `run_main ()` directly.

With `Threads = 4`, one pool **job** covers the whole search. The main
worker and three helpers each run [`run_worker`](lib/search.ml#L804) on the
same position. Each advances through depths independently. The main worker
can be at depth 5 while a helper is at depth 4.

[`start_job`](lib/search_pool.ml#L114) stores the `run_helper` callback
from `get_best_move`. For example, `job.run_helper 2` runs the search on
helper 2 and publishes its counters to `helper_progress.(1)`.

| Lifetime | What to look for |
| --- | --- |
| Between moves | [`worker_loop`](lib/search_pool.ml#L59) sleeps in `await_job`. `pool.ready` wakes it to check `pool.command`. `last_generation` prevents a second run of the same job. |
| One `go` | [`search`](lib/search.ml#L637) holds the root moves, limits, cancellation flag, helper progress slots and a reference to the shared transposition table (TT). The TT itself survives between moves. |
| One worker in that search | [`worker`](lib/search.ml#L654) owns its counters, killer moves and move history. A helper publishes snapshots after each depth and every 2,048 search ticks from depth 2 onward. |
| End of the job | [`finish_worker`](lib/search_pool.ml#L50) decrements `remaining`. The last helper signals `pool.finished`. The pool returns the main result or re-raises a saved exception after cleanup. |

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

Run the [release build](README.md#build-the-engine-locally) with a fresh
table and one worker to reproduce this example:

```sh
printf 'position startpos\ngo depth 3\nquit\n' | _build/default/bin/main.exe
```

1. **Choose a window.** Depth 1 used the full score range. Depth 2 finished
   at +11 centipawns with `e2e4` first. For depth 3,
   [`search_depth`](lib/search.ml#L710) tries `11 ± 100`, so `alpha = -89`
   and `beta = 111`. Each attempt decays the worker's move history. The main
   worker also advances the TT age, separate from the pool's job number.
2. **Score the first move.** [`search_root`](lib/search.ml#L670) plays `e2e4`
   before calling [`pv_search`](lib/search.ml#L267). That spends one ply,
   leaving `depth - 1 = 2`. Black is now to move, so the child gets the
   reversed, negated window `[-111, 89]`. Negating the returned score gives
   White's score. At the depth limit, [`qsearch`](lib/search.ml#L195) checks
   tactical continuations such as captures before settling on a score.
3. **Challenge the leader.** For each remaining move, try a narrow window
   `[best_score, best_score + 1]`. This asks whether the move can beat the
   leader. A strictly better probe earns a wider search if
   `beta - best_score > 1`. Ties keep the earlier move.
   From depth 3, late quiet moves get a shallower probe first, set by
   `late_move_reduction`. If that probe beats the leader, the move is probed
   again at full depth.
4. **Accept or retry.** The best score, +42, lies strictly inside `[-89, 111]`.
   A score at or beyond either bound would repeat **all root moves** at
   depth 3 in the original order with the full window. Both attempts count
   toward nodes, but only the completed depth produces an `info` line.
5. **Report and decide.** [`report_depth`](lib/search.ml#L741) uses the main
   worker's move and follows cached replies to build the principal variation:
   `e2e4 e7e5 b1c3`. The requested depth is 3, so the move is `bestmove e2e4`.
   With more depth available, a stable sort puts higher scores first for
   the next iteration.

### What if time runs out?

Depth 1 always finishes. Between depths, [`should_stop`](lib/search.ml#L792)
checks the depth cap, resolved mate and cancellation. Only the main worker
applies the [soft time limit](UCI.md#search-limits). During deeper searches,
[`Stop.tick`](lib/search.ml#L65) checks cancellation and the hard deadline
every 2,048 ticks. An interruption returns `best_so_far` from the last
completed depth, even if it happens during a retry.
