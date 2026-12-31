open Base
open Requin

let%test_unit "format_uci_score converts internal scores to centipawns" =
  [%test_eq: string] (Uci.format_uci_score 208) "score cp 100";
  [%test_eq: string] (Uci.format_uci_score (-208)) "score cp -100"
;;

let%test_unit "format_uci_score leaves mate scores unscaled" =
  [%test_eq: string] (Uci.format_uci_score 31998) "score mate 1";
  [%test_eq: string] (Uci.format_uci_score (-31998)) "score mate -1"
;;

let%test_unit "parse_go reads lichess-bot clock fields" =
  let { Uci.clock; depth; ponder } =
    Uci.parse_go
      [ "wtime"
      ; "60000"
      ; "btime"
      ; "55000"
      ; "winc"
      ; "2000"
      ; "binc"
      ; "1000"
      ; "movestogo"
      ; "20"
      ]
  in
  [%test_eq: int option] clock.wtime (Some 60000);
  [%test_eq: int option] clock.btime (Some 55000);
  [%test_eq: int] clock.winc 2000;
  [%test_eq: int] clock.binc 1000;
  [%test_eq: int option] clock.movestogo (Some 20);
  [%test_eq: int option] clock.movetime None;
  [%test_eq: int option] depth None;
  assert (not ponder)
;;

let%test_unit "parse_go skips unknown tokens and defaults bad values" =
  let { Uci.clock; depth; ponder } =
    Uci.parse_go
      [ "ponder"; "depth"; "4"; "wtime"; "abc"; "winc"; "x"; "movetime"; "250" ]
  in
  [%test_eq: int option] clock.wtime None;
  [%test_eq: int option] clock.btime None;
  [%test_eq: int] clock.winc 0;
  [%test_eq: int] clock.binc 0;
  [%test_eq: int option] clock.movetime (Some 250);
  [%test_eq: int option] depth (Some 4);
  assert ponder;
  assert (Uci.parse_go [ "wtime"; "100"; "ponder" ]).ponder;
  [%test_eq: int option] (Uci.parse_go [ "wtime" ]).clock.wtime None
;;

let%test_unit "parse_go accepts only a depth within the search's ply limit" =
  let depth args = (Uci.parse_go args).depth in
  [%test_eq: int option] (depth [ "depth"; "3" ]) (Some 3);
  [%test_eq: int option] (depth [ "wtime"; "5000"; "depth"; "4" ]) (Some 4);
  [%test_eq: int option] (depth [ "depth"; "128" ]) (Some 128);
  [%test_eq: int option] (depth [ "depth"; "0" ]) None;
  [%test_eq: int option] (depth [ "depth"; "129" ]) None;
  [%test_eq: int option] (depth [ "depth"; "five" ]) None;
  [%test_eq: int option] (depth [ "wtime"; "5000" ]) None;
  [%test_eq: int option] (depth []) None
;;

let%test_unit "UCI changes the pool size between searches and keeps it across games" =
  let replies = ref [] in
  let send line = replies := line :: !replies in
  let command state line = Uci.handle_line ~send state line |> Option.value_exn in
  let threads (state : Uci.t) = Search_pool.size state.pool in
  let state = command Uci.initial_state "uci" in
  [%test_eq: int] (threads state) 1;
  let state = command state "setoption name Threads value 2" in
  [%test_eq: int] (threads state) (Int.min Uci.max_threads 2);
  let state = command state "position fen k7/8/8/8/8/5n2/6b1/7K w - - 0 1" in
  let state = command state "go depth 2" in
  let state = command state "ucinewgame" in
  let state = command state "setoption name Threads value bad" in
  [%test_eq: int] (threads state) (Int.min Uci.max_threads 2);
  let state = command state "setoption name Threads value 0" in
  [%test_eq: int] (threads state) 1;
  let state = command state "position fen 7k/6Q1/6K1/8/8/8/8/8 b - - 0 1" in
  let state = command state "go wtime 10 btime 10" in
  assert (Option.is_none (Uci.handle_line ~send state "quit"));
  [%test_eq: string list]
    (List.rev_filter !replies ~f:(String.is_prefix ~prefix:"bestmove"))
    [ "bestmove h1g2"; "bestmove 0000" ]
;;

let with_session f =
  let replies = ref [] in
  let send line = replies := line :: !replies in
  let command state line = Uci.dispatch ~send state line |> Option.value_exn in
  let moves () = List.count !replies ~f:(String.is_prefix ~prefix:"bestmove") in
  f ~replies ~send ~command ~moves
;;

let%test_unit "an endless search goes past depth 5 and moves only after stop" =
  with_session (fun ~replies ~send:_ ~command ~moves ->
    List.iter
      [ "go infinite"; "go"; "go nodes 1000"; "go depth 0"; "go wtime abc" ]
      ~f:(fun go ->
        let state = command (command Uci.initial_state "ucinewgame") go in
        let deadline = Unix.gettimeofday () +. 60. in
        while not (List.exists !replies ~f:(String.is_prefix ~prefix:"info depth 7 ")) do
          assert (Float.(Unix.gettimeofday () < deadline));
          Thread.delay 0.001
        done;
        [%test_eq: int] (moves ()) 0;
        ignore (command state "stop" : Uci.t);
        [%test_eq: int] (moves ()) 1;
        replies := []))
;;

let%test_unit "an endless search with nothing left to search waits for stop" =
  with_session (fun ~replies ~send:_ ~command ~moves ->
    List.iter
      [ "7k/6Q1/6K1/8/8/8/8/8 b - - 0 1", "bestmove 0000"
      ; "7k/8/5KQ1/8/8/8/8/8 w - - 0 1", "bestmove g6g7"
      ]
      ~f:(fun (fen, best) ->
        let state = command Uci.initial_state ("position fen " ^ fen) in
        let state = command state "go infinite" in
        Thread.delay 0.1;
        [%test_eq: int] (moves ()) 0;
        ignore (command state "stop" : Uci.t);
        [%test_eq: string] (List.hd_exn !replies) best;
        replies := []))
;;

let%test_unit "a command that waits for the search ends an endless one" =
  List.iter
    [ "position startpos"; "ucinewgame"; "setoption name Hash value 8"; "quit" ]
    ~f:(fun line ->
      with_session (fun ~replies:_ ~send ~command ~moves ->
        let state = command Uci.initial_state "go infinite" in
        ignore (Uci.dispatch ~send state line : Uci.t option);
        [%test_eq: int] (moves ()) 1))
;;

let mate_in_one = "position fen 7k/8/5KQ1/8/8/8/8/8 w - - 0 1"

let%test_unit "a pondering search ignores its limits until ponderhit" =
  with_session (fun ~replies:_ ~send:_ ~command ~moves ->
    List.iter
      [ "position startpos", "go ponder movetime 40"
      ; "position startpos", "go ponder wtime 200 btime 200"
      ; "position startpos", "go ponder depth 2"
      ; mate_in_one, "go ponder wtime 60000 btime 60000"
      ]
      ~f:(fun (position, go) ->
        let before = moves () in
        let state = command (command Uci.initial_state position) go in
        Thread.delay 0.3;
        [%test_eq: int] (moves ()) before;
        let state = command state "ponderhit" in
        let hit = Unix.gettimeofday () in
        while moves () = before do
          assert (Float.(Unix.gettimeofday () -. hit < 10.));
          Thread.delay 0.001
        done;
        let state = command (command state "ponderhit") "stop" in
        [%test_eq: int] (moves ()) (before + 1);
        ignore (command state "ponderhit" : Uci.t)))
;;

let%test_unit "ponderhit keeps the rest of the time budget" =
  with_session (fun ~replies:_ ~send:_ ~command ~moves ->
    let state = command Uci.initial_state "go ponder movetime 800" in
    let state = command state "ponderhit" in
    Thread.delay 0.1;
    [%test_eq: int] (moves ()) 0;
    ignore (command state "position startpos" : Uci.t);
    [%test_eq: int] (moves ()) 1)
;;

let%test_unit "ponderhit without limits keeps searching until stop" =
  with_session (fun ~replies:_ ~send:_ ~command ~moves ->
    let state = command Uci.initial_state "go ponder" in
    let state = command state "ponderhit" in
    Thread.delay 0.1;
    [%test_eq: int] (moves ()) 0;
    ignore (command state "stop" : Uci.t);
    [%test_eq: int] (moves ()) 1)
;;

let%test_unit "a wrong guess ends the pondering search with one move" =
  List.iter
    [ "stop"; "position startpos"; "ucinewgame"; "go depth 1"; "quit" ]
    ~f:(fun line ->
      with_session (fun ~replies:_ ~send ~command ~moves ->
        let state = command Uci.initial_state "setoption name Threads value 2" in
        let state = command state "go ponder wtime 600000 btime 600000" in
        match Uci.dispatch ~send state line with
        | None -> [%test_eq: int] (moves ()) 1
        | Some state ->
          let expected = if String.is_prefix line ~prefix:"go" then 2 else 1 in
          ignore (Uci.dispatch ~send state "quit" : Uci.t option);
          [%test_eq: int] (moves ()) expected))
;;

let%test_unit "bestmove names a legal expected reply" =
  with_session (fun ~replies ~send ~command ~moves:_ ->
    let reply go position =
      let state = Uci.handle_line ~send (command Uci.initial_state position) go in
      ignore (state : Uci.t option);
      Utils.words (List.hd_exn !replies)
    in
    (match reply "go depth 6" "position startpos" with
     | [ "bestmove"; move; "ponder"; answer ] ->
       assert (
         Result.is_ok (Uci.parse_position [ "startpos"; "moves"; move; answer ]))
     | words -> failwith ("no expected reply: " ^ String.concat ~sep:" " words));
    [%test_eq: string list] (reply "go depth 6" mate_in_one) [ "bestmove"; "g6g7" ])
;;

let%test_unit "Hash sets the table size and keeps it across games" =
  let module TT = Transposition_table in
  let command state line = Uci.handle_line ~send:ignore state line |> Option.value_exn in
  let keys =
    List.init 200_000 ~f:(fun i -> Int64.of_int (i * 0x9E3779B1 land 0xFFFFFFFF))
  in
  let survivors (state : Uci.t) =
    List.iter keys ~f:(fun key ->
      TT.store
        state.tt
        ~key
        ~m:Types.Types.none_move
        ~depth:1
        ~bound:TT.BOUND_EXACT
        ~value:0
        ~eval_value:0);
    List.count keys ~f:(fun key -> Option.is_some (TT.probe state.tt key))
  in
  let small = command Uci.initial_state "setoption name Hash value 1" in
  assert (survivors small <= 1024 * 1024 / 16);
  let cleared = command small "ucinewgame" in
  assert (Option.is_none (TT.probe cleared.tt (List.last_exn keys)));
  assert (survivors cleared <= 1024 * 1024 / 16);
  let large = command small "setoption name hash value 64" in
  assert (survivors large > 190_000);
  assert (phys_equal (command large "setoption name Hash value bad").tt large.tt);
  assert (phys_equal (command large "setoption name Hash value 64").tt large.tt)
;;

let%test_unit "stop drains the active search before accepting the next position" =
  let moves = ref [] in
  let ready = ref false in
  let send line =
    if String.equal line "readyok" then ready := true;
    if String.is_prefix line ~prefix:"bestmove" then moves := line :: !moves
  in
  let command state line = Uci.dispatch ~send state line |> Option.value_exn in
  let state = command Uci.initial_state "setoption name Threads value 2" in
  let state = command state "go wtime 60000 btime 60000 winc 1000 binc 1000" in
  let state = command state "" in
  let state = command state "isready" in
  assert !ready;
  let state = command state "stop" in
  let state = command state "stop" in
  [%test_eq: int] (List.length !moves) 1;
  let state = command state "position fen k7/8/8/8/8/5n2/6b1/7K w - - 0 1" in
  let state = command state "go depth 2" in
  assert (Option.is_none (Uci.dispatch ~send state "quit"));
  [%test_eq: int] (List.length !moves) 2;
  [%test_eq: string] (List.hd_exn !moves) "bestmove h1g2"
;;

let%test_unit "returning to one worker reproduces the default search" =
  let replies = ref [] in
  let send line =
    let fields = Utils.words line in
    match fields with
    | "info" :: "depth" :: _ ->
      let before, after = List.split_while fields ~f:(String.( <> ) "nps") in
      replies := (before @ List.drop after 2) :: !replies
    | "bestmove" :: _ -> replies := fields :: !replies
    | _ -> ()
  in
  let command state line = Uci.handle_line ~send state line |> Option.value_exn in
  let state = command Uci.initial_state "ucinewgame" in
  let state = command state "go depth 3" in
  let expected = !replies in
  [%test_eq: int] (List.length expected) 4;
  let state = command state "setoption name Threads value 2" in
  let state = command state "go depth 3" in
  let state = command state "setoption name Threads value 1" in
  let state = command state "ucinewgame" in
  replies := [];
  let state = command state "go depth 3" in
  assert (Option.is_none (Uci.handle_line ~send state "quit"));
  [%test_eq: string list list] !replies expected
;;

let%test_unit "parallel searches populate the game table across thread changes" =
  let module TT = Transposition_table in
  let module P = Position.Position in
  let command state line = Uci.handle_line ~send:ignore state line |> Option.value_exn in
  let cached (state : Uci.t) =
    List.exists (Movegen.MoveGen.generate_legal state.pos) ~f:(fun move ->
      Option.is_some (TT.probe state.tt (P.key (P.do_move' state.pos move))))
  in
  let state = command Uci.initial_state "ucinewgame" in
  let state = command state "setoption name Threads value 2" in
  let state = command state "go depth 3" in
  assert (cached state);
  let state = command state "setoption name Threads value 1" in
  assert (cached state);
  let state = command state "ucinewgame" in
  assert (not (cached state))
;;

let%test_unit "move history lasts between searches until a new game or evaluator" =
  let nodes = ref [] in
  let send line =
    match Utils.words line with
    | "info" :: "depth" :: fields ->
      let after = List.drop_while fields ~f:(String.( <> ) "nodes") in
      nodes := List.nth_exn after 1 :: !nodes
    | _ -> ()
  in
  let command state line = Uci.handle_line ~send state line |> Option.value_exn in
  let search (state : Uci.t) =
    nodes := [];
    let state = command { state with tt = Transposition_table.mk () } "go depth 5" in
    state, !nodes
  in
  let state = command Uci.initial_state "ucinewgame" in
  let state, first = search state in
  let state, second = search state in
  assert (not (List.equal String.equal first second));
  let restarted line =
    let _, searched = search (command state line) in
    [%test_eq: string list] searched first
  in
  restarted "ucinewgame";
  restarted "setoption name EvalFile value <empty>"
;;

let%test_unit "workers keep their own move history and share corrections" =
  let command state line =
    let state : Uci.t = Uci.handle_line ~send:ignore state line |> Option.value_exn in
    [%test_eq: int] (Array.length state.histories) (Search_pool.size state.pool);
    let corrections = Array.map state.histories ~f:History.correction in
    let correct table = Correction.apply (Some table) Position.Position.from_start_pos 0 in
    assert (Array.for_all corrections ~f:(fun table -> correct table = 0));
    Correction.update
      corrections.(0)
      Position.Position.from_start_pos
      ~depth:7
      ~raw:0
      ~score:128
      ~bound:Transposition_table.BOUND_EXACT;
    assert (Array.for_all corrections ~f:(fun table -> correct table > 0));
    state
  in
  let state = command Uci.initial_state "setoption name Threads value 2" in
  let state = command state "ucinewgame" in
  ignore (command state "setoption name Threads value 1" : Uci.t)
;;
