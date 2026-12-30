open Requin
open Base
open Types
module P = Position.Position
module S = Search
module T = Types
module M = Movegen.MoveGen

let create_pos pieces side_to_move =
  let pos = { (P.mk ()) with side_to_move } in
  let pos =
    List.fold pieces ~init:pos ~f:(fun pos (piece, sq) -> P.put_piece pos piece sq)
  in
  P.set_state pos
;;

let play_uci_moves pos moves =
  match Uci.play_moves pos moves with
  | Ok pos -> pos
  | Error message -> failwith message
;;

let%test_unit "is_draw recognizes dead material with no move history" =
  List.iter
    [ "4k3/8/8/8/8/8/8/4K3 w - - 0 1"
    ; "4k3/8/8/8/8/8/2N5/4K3 w - - 0 1"
    ; "4k3/8/8/1B6/8/8/8/4K3 b - - 0 1"
    ; "4k3/8/2b5/8/B3B3/8/8/4K3 w - - 0 1"
    ; "4k3/8/8/2b5/8/4B3/8/4K3 b - - 0 1"
    ]
    ~f:(fun fen ->
      let pos = P.from_fen fen |> Stdlib.Result.get_ok in
      [%test_result: bool] (P.is_draw pos 0) ~expect:true)
;;

let%test_unit "is_draw retains material that can allow mate" =
  List.iter
    [ "4k3/8/8/8/8/8/2N2N2/4K3 w - - 0 1"
    ; "4k3/8/2n5/8/8/8/2N5/4K3 w - - 0 1"
    ; "4k3/8/8/8/8/8/2N2B2/4K3 w - - 0 1"
    ; "4k3/8/2b5/8/8/4B3/8/4K3 w - - 0 1"
    ; "4k3/8/2b5/8/B7/8/7P/4K3 w - - 0 1"
    ; "4k3/8/8/8/8/8/2R5/4K3 w - - 0 1"
    ; "4k3/8/8/8/8/8/2Q5/4K3 w - - 0 1"
    ]
    ~f:(fun fen ->
      let pos = P.from_fen fen |> Stdlib.Result.get_ok in
      [%test_result: bool] (P.is_draw pos 1) ~expect:false)
;;

let%test_unit "qsearch scores a lone bishop versus king as a draw" =
  let pos = P.from_fen "8/8/2b5/5k2/8/8/5K2/8 b - - 0 104" |> Stdlib.Result.get_ok in
  let score =
    S.qsearch
      pos
      (-T.value_infinite)
      T.value_infinite
      false
      1
      ~stats:(S.mk_stats ())
      ~quiet_check_plies:S.qsearch_quiet_check_plies
      ~check_depth:S.qsearch_check_depth
  in
  [%test_result: int] score ~expect:T.value_draw
;;

let%test_unit "qsearch scores stalemate before stand pat and depth limits" =
  let pos = P.from_fen "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1" |> Stdlib.Result.get_ok in
  assert (not (P.is_in_check pos));
  assert (List.is_empty (M.generate_legal pos));
  List.iter [ 3; T.max_ply ] ~f:(fun ply ->
    List.iter
      [ -T.value_infinite, T.value_infinite; -4000, -3000; 100, 200 ]
      ~f:(fun (alpha, beta) ->
        let score =
          S.qsearch
            pos
            alpha
            beta
            false
            ply
            ~stats:(S.mk_stats ())
            ~quiet_check_plies:S.qsearch_quiet_check_plies
            ~check_depth:1
        in
        [%test_result: int] score ~expect:T.value_draw))
;;

let%test_unit "qsearch scores checkmate before exhausted search budgets" =
  let pos = P.from_fen "7k/6Q1/6K1/8/8/8/8/8 b - - 0 1" |> Stdlib.Result.get_ok in
  assert (P.is_in_check pos);
  assert (List.is_empty (M.generate_legal pos));
  List.iter [ 1; 7; T.max_ply ] ~f:(fun ply ->
    List.iter [ 1; 0 ] ~f:(fun check_depth ->
      let score =
        S.qsearch
          pos
          (-T.value_infinite)
          T.value_infinite
          false
          ply
          ~stats:(S.mk_stats ())
          ~quiet_check_plies:0
          ~check_depth
      in
      [%test_result: int] score ~expect:(-(T.value_mate - ply))))
;;

let%test_unit "qsearch finds a quiet mate only when checks are enabled" =
  let pos = P.from_fen "7k/5Q2/6K1/8/8/8/8/8 w - - 0 1" |> Stdlib.Result.get_ok in
  let search quiet_check_plies =
    S.qsearch
      pos
      (-T.value_infinite)
      T.value_infinite
      true
      1
      ~stats:(S.mk_stats ())
      ~quiet_check_plies
      ~check_depth:S.qsearch_check_depth
  in
  [%test_result: int] (search 1) ~expect:(T.value_mate - 2);
  [%test_result: int] (search 0) ~expect:(S.static_eval (S.mk_stats ()) pos true)
;;

let%test_unit "a second quiet-check ply sees Qg2 mate after bxa3" =
  let pos = P.from_fen "8/8/8/8/8/r5k1/1P3q2/7K w - - 0 1" |> Stdlib.Result.get_ok in
  let search quiet_check_plies =
    S.qsearch
      pos
      (-T.value_infinite)
      T.value_infinite
      true
      1
      ~stats:(S.mk_stats ())
      ~quiet_check_plies
      ~check_depth:S.qsearch_check_depth
  in
  let stand_pat = S.static_eval (S.mk_stats ()) pos true in
  assert (search 1 > stand_pat);
  [%test_result: int] (search S.qsearch_quiet_check_plies) ~expect:stand_pat
;;

let%test_unit "qsearch stops evasions at either the ply or countercheck limit" =
  let pos = P.from_fen "4k3/8/8/8/8/8/4r3/4K3 w - - 0 1" |> Stdlib.Result.get_ok in
  let search ply check_depth =
    S.qsearch
      pos
      (-T.value_infinite)
      T.value_infinite
      true
      ply
      ~stats:(S.mk_stats ())
      ~quiet_check_plies:0
      ~check_depth
  in
  let eval = S.static_eval (S.mk_stats ()) pos true in
  [%test_result: int] (search T.max_ply 1) ~expect:eval;
  [%test_result: int] (search (T.max_ply - 1) 0) ~expect:eval;
  assert (search (T.max_ply - 1) 1 > eval)
;;

let%test_unit "qsearch mobility check agrees with legal move generation" =
  List.iter
    [ (* Unpinned pawn push, king move, and a position where only the knight
         can move exercise the two fast paths and the full-generation fallback. *)
      "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    ; "7k/R7/6K1/8/8/8/8/8 b - - 0 1"
    ; "n6k/5Q2/6K1/8/8/8/8/8 b - - 0 1"
    ; (* Stalemate, including a pinned knight that has pseudo-legal moves. *)
      "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1"
    ; "7k/5Qn1/5BK1/8/8/8/8/8 b - - 0 1"
    ; (* A pinned pawn can still push along the pin line. *)
      "7k/5Q2/6Kp/8/8/8/8/7R b - - 0 1"
    ; "4k3/P7/8/8/8/8/8/4K3 w - - 0 1"
    ]
    ~f:(fun fen ->
      let pos = P.from_fen fen |> Stdlib.Result.get_ok in
      assert (not (P.is_in_check pos));
      let has_move = not (List.is_empty (M.generate_legal pos)) in
      [%test_result: bool] (M.has_legal_non_check_move pos) ~expect:has_move;
      let is_white = P.is_white_to_move pos in
      let score =
        S.qsearch
          pos
          123
          124
          is_white
          T.max_ply
          ~stats:(S.mk_stats ())
          ~quiet_check_plies:0
          ~check_depth:1
      in
      [%test_result: int]
        score
        ~expect:(if has_move then S.static_eval (S.mk_stats ()) pos is_white else T.value_draw))
;;

let search_with_infos ?budget pos depth =
  let infos = ref [] in
  let on_info info = infos := info :: !infos in
  let best_move = S.get_best_move ~on_info ?budget pos depth in
  best_move, List.rev !infos
;;

let%test_unit "search scores Kxf2 after the queen trade as a draw" =
  let pos = P.from_fen "8/8/2b5/5k2/8/8/5q2/4K3 w - - 0 104" |> Stdlib.Result.get_ok in
  let best, infos = search_with_infos pos 3 in
  [%test_result: string] (T.show_move best) ~expect:"e1f2";
  [%test_result: int] (List.last_exn infos).score ~expect:T.value_draw
;;

let%test_unit "search can find mate with two knights against a lone king" =
  let pos = P.from_fen "7k/5K2/5N2/4N3/8/8/8/8 w - - 0 1" |> Stdlib.Result.get_ok in
  let _, infos = search_with_infos pos 2 in
  [%test_result: int] (List.last_exn infos).score ~expect:(T.value_mate - 1)
;;

let check_cumulative_infos infos =
  ignore
  @@ List.fold infos ~init:None ~f:(fun previous (info : S.info) ->
    [%test_result: int] info.nodes ~expect:(info.main_nodes + info.qnodes);
    assert (info.seldepth >= 1 && info.seldepth <= T.max_ply);
    assert (Float.(info.elapsed > 0.));
    [%test_result: int]
      info.nps
      ~expect:(Int.of_float (Float.of_int info.nodes /. info.elapsed));
    let sum counts = Array.fold counts ~init:0 ~f:( + ) in
    [%test_result: int] (sum info.fh_stage) ~expect:(sum info.fh_index);
    [%test_result: int] (sum info.fh_stage) ~expect:(sum info.fh_depth);
    (match previous with
     | None -> [%test_result: int] info.depth ~expect:1
     | Some (previous : S.info) ->
       [%test_result: int] info.depth ~expect:(previous.depth + 1);
       assert (info.main_nodes > previous.main_nodes);
       assert (info.qnodes >= previous.qnodes);
       assert (info.seldepth >= previous.seldepth);
       assert (Float.(info.elapsed >= previous.elapsed));
       assert (info.aspiration_retries >= previous.aspiration_retries);
       let retry_nodes = info.aspiration_nodes - previous.aspiration_nodes in
       (* Each completed iteration includes all failed attempts plus at least
          one node of work in the successful attempt. *)
       assert (info.nodes - previous.nodes > retry_nodes);
       List.iter
         [ previous.fh_stage, info.fh_stage
         ; previous.fh_index, info.fh_index
         ; previous.fh_depth, info.fh_depth
         ]
         ~f:(fun (before, after) ->
           Array.iteri before ~f:(fun idx count -> assert (after.(idx) >= count))));
    Some info)
;;

let%test_unit "search info accumulates work across iterative deepening" =
  let _, infos = search_with_infos P.from_start_pos 3 in
  [%test_result: int] (List.length infos) ~expect:3;
  check_cumulative_infos infos;
  let first = List.hd_exn infos in
  let _, shallow_infos = search_with_infos P.from_start_pos 1 in
  let shallow = List.hd_exn shallow_infos in
  [%test_result: int] first.nodes ~expect:shallow.nodes;
  [%test_result: int] first.aspiration_retries ~expect:0;
  [%test_result: int] first.aspiration_nodes ~expect:0
;;

let%test_unit "search info includes aspiration retries and actual mate depth" =
  let pos =
    P.from_fen "8/2p2p2/1nR4p/4k2K/1N2p2N/3p1n2/3Q2b1/b4RB1 w - - 0 1"
    |> Stdlib.Result.get_ok
  in
  let _, infos = search_with_infos pos 5 in
  check_cumulative_infos infos;
  let last = List.last_exn infos in
  [%test_result: int] last.depth ~expect:3;
  assert (last.aspiration_retries > 0);
  assert (last.aspiration_nodes > 0);
  assert (last.nodes > last.aspiration_nodes)
;;

let%test_unit "depth_one_white_capture_undefended_rook" =
  let pos =
    create_pos [ T.W_KING, T.E1; T.B_KING, T.E8; T.W_ROOK, T.A1; T.B_ROOK, T.A8 ] T.WHITE
  in
  let best_move = S.get_best_move pos 1 in
  assert (T.equal_move best_move @@ T.mk_move T.A8 T.A1)
;;

let%test_unit "depth_one_black_capture_undefended_rook" =
  let pos =
    create_pos [ T.W_KING, T.E1; T.B_KING, T.E8; T.W_ROOK, T.A1; T.B_ROOK, T.A8 ] T.BLACK
  in
  let best_move = S.get_best_move pos 1 in
  assert (T.equal_move best_move @@ T.mk_move T.A1 T.A8)
;;

let%test_unit "depth_two_white_win_material" =
  let pos =
    create_pos
      [ T.W_KING, T.E1
      ; T.B_KING, T.B5
      ; T.W_ROOK, T.D4
      ; T.B_BISHOP, T.A4
      ; T.B_BISHOP, T.H4
      ]
      T.WHITE
  in
  let best_move = S.get_best_move pos 2 in
  (* Capture undefended bishop *)
  assert (T.equal_move best_move @@ T.mk_move T.H4 T.D4)
;;

let%test_unit "depth_two_black_win_material" =
  let pos =
    create_pos
      [ T.W_KING, T.H1
      ; T.B_KING, T.B5
      ; T.B_ROOK, T.C2
      ; T.W_BISHOP, T.H2
      ; T.W_BISHOP, T.A2
      ]
      T.BLACK
  in
  let best_move = S.get_best_move pos 3 in
  (* Capture undefended bishop *)
  assert (T.equal_move best_move @@ T.mk_move T.A2 T.C2)
;;

let%test_unit "depth_three_white_promotes" =
  let pos =
    create_pos
      [ T.W_KING, T.F1; T.B_KING, T.A8; T.W_ROOK, T.D2; T.W_PAWN, T.E7; T.B_ROOK, T.E8 ]
      T.WHITE
  in
  let best_move = S.get_best_move pos 3 in
  assert (T.equal_move best_move @@ T.mk_move T.D8 T.D2)
;;

let check_best_move fen ~depth ~expect =
  let pos = P.from_fen fen |> Stdlib.Result.get_ok in
  [%test_result: string] (T.show_move (S.get_best_move pos depth)) ~expect
;;

let%test_unit "white_checkmate_in_one" =
  check_best_move
    "r1bqkb1r/pppp1ppp/2n2n2/4p2Q/2B1P3/8/PPPP1PPP/RNB1K1NR w KQkq - 4 4"
    ~depth:1
    ~expect:"h5f7"
;;

let%test_unit "black_checkmate_in_one" =
  check_best_move
    "5rk1/NQp1q1pp/2B1p3/4P1p1/B1p2P2/N1P2R1K/B7/Q4nr1 b - - 0 1"
    ~depth:1
    ~expect:"g5g4"
;;

let%test_unit "white_checkmate_in_two" =
  check_best_move
    "r1bq3r/ppp1nQ2/2kp1N2/2b3n1/4P3/8/P2N1PPP/1RR3K1 w - - 0 1"
    ~depth:3
    ~expect:"f7d5"
;;

let%test_unit "white_checkmate_in_two_v2" =
  check_best_move
    "8/2p2p2/1nR4p/4k2K/1N2p2N/3p1n2/3Q2b1/b4RB1 w - - 0 1"
    ~depth:3
    ~expect:"d2e1"
;;

let%test_unit "black mate in two" =
  check_best_move
    "3r2k1/2P2p1p/4p1p1/8/3b1Q2/8/3p1RPP/3q1BK1 b - - 0 1"
    ~depth:3
    ~expect:"d1f1"
;;

let%test_unit "white mate in three (hard)" =
  check_best_move "7k/4K1pp/7N/8/8/8/8/B7 w - - 0 1" ~depth:12 ~expect:"a1f6"
;;

let%test_unit "black mate in three" =
  check_best_move
    "8/2b2r1P/2P4k/1pK3n1/1N1R1N2/nqp5/8/8 b - - 0 1"
    ~depth:7
    ~expect:"f7f5"
;;

let%test_unit "completed depths report legal lines starting with the chosen move" =
  let pos = P.from_start_pos in
  let best, infos = search_with_infos pos 5 in
  List.iter infos ~f:(fun (info : S.info) ->
    assert (not (List.is_empty info.pv));
    ignore (play_uci_moves pos (List.map info.pv ~f:T.show_move) : P.t));
  let final = List.last_exn infos in
  assert (T.equal_move (List.hd_exn final.pv) best)
;;

let%test_unit "find the only drawing king move without prior game history" =
  let pos = P.from_fen "8/8/8/8/3k2p1/2p3P1/2P1K3/8 w - - 0 1" |> Stdlib.Result.get_ok in
  let best, infos = search_with_infos pos 8 in
  [%test_result: string] (T.show_move best) ~expect:"e2f2";
  [%test_result: int] (List.last_exn infos).score ~expect:T.value_draw
;;

let store_pv_move tt pos m =
  let module TT = Transposition_table in
  TT.store
    tt
    ~key:(P.key pos)
    ~m
    ~depth:1
    ~bound:TT.BOUND_EXACT
    ~value:T.value_draw
    ~eval_value:T.value_draw
;;

let%test_unit "reported PV ignores a cached move from an empty square" =
  let tt = Transposition_table.mk () in
  let pos = P.from_start_pos in
  store_pv_move tt pos (T.mk_move T.E5 T.E4);
  assert (List.is_empty (S.pv_from_tt pos tt 1))
;;

let%test_unit "reported PV stops at halfmove 100 even when the last move gives check" =
  let pos = P.from_fen "8/8/5K2/3r4/8/8/8/k7 b - - 99 1" |> Stdlib.Result.get_ok in
  let find_move pos uci =
    List.find_exn (M.generate_legal pos) ~f:(fun m -> String.equal (T.show_move m) uci)
  in
  List.iter [ "d5d6"; "d5d4" ] ~f:(fun uci ->
    let tt = Transposition_table.mk () in
    let move = find_move pos uci in
    let next = P.do_move' pos move in
    store_pv_move tt pos move;
    store_pv_move tt next (find_move next "f6g7");
    [%test_result: string list]
      (List.map (S.pv_from_tt pos tt 2) ~f:T.show_move)
      ~expect:[ uci ])
;;

let%test_unit "checkmate on halfmove 100 keeps its mate score and PV" =
  let pos = P.from_fen "7k/5Q2/6K1/8/8/8/8/8 w - - 99 1" |> Stdlib.Result.get_ok in
  let best, infos = search_with_infos pos 2 in
  let final = List.last_exn infos in
  [%test_result: int] final.score ~expect:(T.value_mate - 1);
  [%test_result: string list] (List.map final.pv ~f:T.show_move) ~expect:[ T.show_move best ];
  let mate = P.do_move' pos best in
  [%test_result: int] (P.rule50_count mate) ~expect:100;
  assert (P.is_in_check mate && List.is_empty (M.generate_legal mate))
;;

let%test_unit "has_repeated remembers a repetition until a capture or pawn move" =
  let start = P.from_fen "4k3/8/8/8/8/8/P7/K6R w - - 0 1" |> Stdlib.Result.get_ok in
  let shuffle = [ "h1h2"; "e8e7"; "h2h1"; "e7e8" ] in
  List.iter
    [ [], false
    ; List.take shuffle 3, false
    ; shuffle, true
    ; shuffle @ [ "h1g1" ], true
    ; shuffle @ [ "h1g1"; "e8d7"; "g1g5"; "d7d6" ], true
    ; shuffle @ [ "a2a3" ], false
    ; shuffle @ [ "a2a3"; "e8e7"; "h1h2"; "e7e6"; "h2h3" ], false
    ]
    ~f:(fun (moves, expect) ->
      [%test_result: bool] (P.has_repeated (play_uci_moves start moves)) ~expect)
;;

let%test_unit "reported PV ends with the move that reaches threefold repetition" =
  let pos =
    play_uci_moves
      P.from_start_pos
      (Utils.words
         "e2e4 e7e5 b1c3 f8c5 c3a4 c5f2 e1f2 d8h4 f2e3 h4f4 e3d3 d7d5 d3c3 f4e4 \
          c3b3 b8a6 a2a3 e4a4 b3a4 a6c5 a4b4 a7a5 b4c5 g8e7 f1b5 e8d8 b5c6 b7b6 \
          c5b5 e7c6 b5c6 c8b7 c6b5 b7a6 b5c6 a6b7")
  in
  let best, infos = search_with_infos pos 8 in
  let final = List.last_exn infos in
  [%test_result: int] final.depth ~expect:8;
  [%test_result: string] (T.show_move best) ~expect:"c6b5";
  [%test_result: int] final.score ~expect:T.value_draw;
  let cycle = [ "c6b5"; "b7a6"; "b5c6"; "a6b7" ] in
  [%test_result: string list] (List.map final.pv ~f:T.show_move) ~expect:cycle;
  let repeated = play_uci_moves pos cycle in
  assert (P.is_threefold_repetition repeated);
  let tt = Transposition_table.mk () in
  store_pv_move tt repeated best;
  assert (List.is_empty (S.pv_from_tt repeated tt 1))
;;

[@@@ocamlformat "disable"]

let%test_unit "root search avoids a drawing repetition move" =
  (* Lichess: https://lichess.org/pbyr36Lp *)
  let pos = play_uci_moves P.from_start_pos [ "e2e4"; "b8c6"; "d2d4"; "h7h5"; "g1f3"; "g8f6"; "d4d5"; "c6b4"; "e4e5"; "f6d5"; "a2a3"; "b4c2"; "d1c2"; "e7e6"; "f1d3"; "d8e7"; "e1g1"; "e7c5"; "b1c3"; "h5h4"; "c1d2"; "h4h3"; "b2b4"; "c5c6"; "b4b5"; "c6c5"; "g2g3"; "a7a6"; "b5a6"; "a8a6"; "d3a6"; "b7a6"; "f1b1"; "f8e7"; "c2b2"; "e8g8"; "c3e4"; "c5c4"; "e4g5"; "f7f6"; "g5h3"; "c4e4"; "b2b3"; "f6e5"; "h3g5"; "e7g5"; "f3g5"; "e4e2"; "d2e3"; "f8f5"; "b1e1"; "e2g4"; "a1c1"; "f5g5"; "b3b8"; "g5h5"; "b8c8"; "g8h7"; "c8d7"; "g4h3"; "e3c5"; "h3h2"; "g1f1"; "h2h3"; "f1e2"; "h3f5"; "d7a4"; "h5h2"; "a4a6"; "e5e4"; "e1f1"; "f5f3"; "e2e1"; "e6e5"; "a6e2"; "f3f5"; "c1c4"; "e4e3"; "c5e3"; "h7g8"; "c4c5"; "c7c6"; "c5c6"; "g8h8"; "c6c5"; "d5e3"; "e2e3"; "f5b1"; "e1e2"; "b1a2"; "e2f3"; "a2f7"; "f3e4"; "f7g6"; "e4e5"; "h2h5"; "e5f4"; "g6f7"; "f4g4"; "f7g6"; "g4f4"; "g6f7"; "f4g4"; "f7g6" ] in
  assert (not (P.is_draw pos 0));
  let repeated_pos = play_uci_moves pos [ "g4f4" ] in
  assert (P.is_draw repeated_pos 1);
  let best_move = S.get_best_move pos 8 in
  assert (not (T.equal_move best_move @@ T.mk_move T.F4 T.G4))
;;
[@@@ocamlformat "enable"]

let%test_unit "white avoids third repetition move from advantageous position" =
  (* https://lichess.org/H9Rj5tT4/black#84 *)
  let pos =
    play_uci_moves
      P.from_start_pos
      [ "e2e4"
      ; "c7c5"
      ; "b1c3"
      ; "e7e6"
      ; "g1f3"
      ; "b8c6"
      ; "d2d4"
      ; "c5d4"
      ; "f3d4"
      ; "a7a6"
      ; "d4c6"
      ; "b7c6"
      ; "f1e2"
      ; "d7d5"
      ; "c1e3"
      ; "g8f6"
      ; "e4e5"
      ; "f6d7"
      ; "f2f4"
      ; "a6a5"
      ; "e1g1"
      ; "c8a6"
      ; "e2a6"
      ; "a8a6"
      ; "d1g4"
      ; "h7h5"
      ; "g4g3"
      ; "h5h4"
      ; "g3g4"
      ; "a6a8"
      ; "a2a3"
      ; "d8b8"
      ; "b2b3"
      ; "g7g6"
      ; "f1e1"
      ; "f8c5"
      ; "e3c5"
      ; "d7c5"
      ; "a1c1"
      ; "b8b6"
      ; "g1h1"
      ; "h4h3"
      ; "g2h3"
      ; "c5d7"
      ; "g4g3"
      ; "b6c5"
      ; "a3a4"
      ; "c5b4"
      ; "h1g2"
      ; "e8f8"
      ; "c1d1"
      ; "f8g7"
      ; "c3a2"
      ; "b4c5"
      ; "a2c3"
      ; "h8h5"
      ; "g3e3"
      ; "a8h8"
      ; "e3c5"
      ; "d7c5"
      ; "e1e3"
      ; "c5a6"
      ; "c3e2"
      ; "c6c5"
      ; "e3f3"
      ; "a6b4"
      ; "c2c3"
      ; "b4c6"
      ; "c3c4"
      ; "d5d4"
      ; "e2c1"
      ; "h8b8"
      ; "c1e2"
      ; "b8b7"
      ; "e2g3"
      ; "h5h8"
      ; "g3e4"
      ; "h8d8"
      ; "e4c5"
      ; "b7c7"
      ; "c5a6"
      ; "c7a7"
      ; "a6c5"
      ; "a7c7"
      ]
  in
  let best_move = S.get_best_move pos 5 in
  assert (not (T.equal_move best_move @@ T.mk_move T.A6 T.C5))
;;

let%test_unit "see_ge accepts a free rook capture" =
  let pos =
    create_pos [ T.W_KING, T.E1; T.B_KING, T.E8; T.W_ROOK, T.A1; T.B_ROOK, T.A8 ] T.WHITE
  in
  let move = T.mk_move T.A8 T.A1 in
  assert (P.see_ge pos move T.rook_value)
;;

let%test_unit "see_ge rejects thresholds above a free rook capture" =
  let pos =
    create_pos [ T.W_KING, T.E1; T.B_KING, T.E8; T.W_ROOK, T.A1; T.B_ROOK, T.A8 ] T.WHITE
  in
  let move = T.mk_move T.A8 T.A1 in
  assert (not (P.see_ge pos move T.queen_value))
;;

let%test_unit "see_ge distinguishes an even exchange from a material gain" =
  let pos =
    create_pos [ T.W_KING, T.E1; T.B_KING, T.B8; T.W_ROOK, T.A1; T.B_ROOK, T.A8 ] T.WHITE
  in
  let move = T.mk_move T.A8 T.A1 in
  assert (P.see_ge pos move 0);
  assert (not (P.see_ge pos move 1))
;;

let%test_unit "see_ge sees an x-ray rook recapture behind the captured pawn" =
  let pos =
    create_pos
      [ T.W_KING, T.G1; T.B_KING, T.G8; T.W_QUEEN, T.D1; T.B_PAWN, T.D5; T.B_ROOK, T.D8 ]
      T.WHITE
  in
  let move = T.mk_move T.D5 T.D1 in
  assert (not (P.see_ge pos move 0))
;;

let%test_unit "see_ge ignores a pinned recapturing knight" =
  let pos =
    create_pos
      [ T.W_KING, T.G1
      ; T.B_KING, T.E8
      ; T.W_ROOK, T.E1
      ; T.W_ROOK, T.C1
      ; T.B_KNIGHT, T.E7
      ; T.B_BISHOP, T.C8
      ]
      T.WHITE
  in
  let move = T.mk_move T.C8 T.C1 in
  assert (P.see_ge pos move 100)
;;

let%test_unit "see_ge falls back to the simple threshold check on promotions" =
  let pos = create_pos [ T.W_KING, T.H1; T.B_KING, T.A8; T.W_PAWN, T.E7 ] T.WHITE in
  let move = T.mk_move ~move_type:T.PROMOTION ~ppt:(Some T.QUEEN) T.E8 T.E7 in
  (* Non-normal moves currently bypass full SEE and use the simple 0 >= threshold fallback. *)
  assert (P.see_ge pos move 0);
  assert (not (P.see_ge pos move 1))
;;

let%test_unit "pseudo_legal accepts kingside castling when available" =
  let pos = P.from_fen "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1" |> Stdlib.Result.get_ok in
  let move = T.mk_move ~move_type:T.CASTLING T.H1 T.E1 in
  assert (P.pseudo_legal pos move)
;;

let%test_unit "evaluation corrections affect pruning but stay out of the TT" =
  let module TT = Transposition_table in
  let pos = P.set_state P.from_start_pos in
  P.set_static_eval pos 0;
  let history_tbl = History.mk () in
  let correction = History.correction history_tbl in
  Correction.update correction pos ~depth:7 ~raw:0 ~score:128 ~bound:TT.BOUND_EXACT;
  let tt = TT.mk ~megabytes:1 () in
  let stats = S.mk_stats ~correction () in
  let search ~is_pv alpha beta =
    S.pv_search
      pos
      0
      1
      alpha
      beta
      true
      1
      ~stats
      ~tt
      ~killers:(Killer.mk ())
      ~is_null_window:(not is_pv)
      ~is_pv
      ~history_tbl
      ~previous:History.no_previous_move
  in
  let beta = 8 - S.reverse_futility_margin 1 in
  [%test_eq: int] (search ~is_pv:false (beta - 1) beta) beta;
  [%test_eq: int] stats.nodes 1;
  ignore (search ~is_pv:true S.initial_alpha S.initial_beta : int);
  [%test_eq: int] (TT.probe tt (P.key pos) |> Option.value_exn).eval_value 0
;;

let%test_unit "castling cutoffs earn history without creating a killer" =
  let module TT = Transposition_table in
  let pos = P.from_fen "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1" |> Stdlib.Result.get_ok in
  let castle = T.mk_move ~move_type:T.CASTLING T.H1 T.E1 in
  let tt = TT.mk ~megabytes:1 () in
  TT.store
    tt
    ~key:(P.key pos)
    ~m:castle
    ~depth:1
    ~bound:TT.BOUND_UPPER
    ~value:0
    ~eval_value:T.value_none;
  let history_tbl = History.mk () in
  let previous = History.no_previous_move in
  let killers = Killer.mk () in
  let score =
    S.pv_search
      pos
      0
      1
      (-30000)
      (-29999)
      true
      1
      ~stats:(S.mk_stats ())
      ~tt
      ~killers
      ~is_null_window:false
      ~is_pv:true
      ~history_tbl
      ~previous
  in
  [%test_eq: int] score (-29999);
  assert (List.is_empty (Killer.get_killers killers 1));
  assert (History.get history_tbl ~previous castle T.W_KING > 0)
;;

let%test_unit "pseudo_legal accepts queen promotion push" =
  let pos = create_pos [ T.W_KING, T.H1; T.B_KING, T.A8; T.W_PAWN, T.E7 ] T.WHITE in
  let move = T.mk_move ~move_type:T.PROMOTION ~ppt:(Some T.QUEEN) T.E8 T.E7 in
  assert (P.pseudo_legal pos move)
;;

let%test_unit "pseudo_legal rejects impossible en passant capture" =
  let pos = P.from_fen "4k3/8/8/3pP3/8/8/8/4K3 w - - 0 1" |> Stdlib.Result.get_ok in
  let move = T.mk_move ~move_type:T.EN_PASSANT T.D6 T.E5 in
  assert (not (P.pseudo_legal pos move))
;;

let%test_unit "capture_order_score prefers more valuable victims" =
  let pos =
    create_pos
      [ T.W_KING, T.G1
      ; T.B_KING, T.G8
      ; T.W_KNIGHT, T.E4
      ; T.B_PAWN, T.C5
      ; T.B_QUEEN, T.F6
      ]
      T.WHITE
  in
  let take_pawn = T.mk_move T.C5 T.E4 in
  let take_queen = T.mk_move T.F6 T.E4 in
  assert (
    Move_picker.capture_order_score pos take_queen
    > Move_picker.capture_order_score pos take_pawn)
;;

let%test_unit "capture_order_score prefers cheaper attackers for the same victim" =
  let pos =
    create_pos
      [ T.W_KING, T.G1; T.B_KING, T.G8; T.W_PAWN, T.E4; T.W_QUEEN, T.A4; T.B_QUEEN, T.D5 ]
      T.WHITE
  in
  let pawn_takes_queen = T.mk_move T.D5 T.E4 in
  let queen_takes_queen = T.mk_move T.D5 T.A4 in
  assert (
    Move_picker.capture_order_score pos pawn_takes_queen
    > Move_picker.capture_order_score pos queen_takes_queen)
;;

let%test_unit "capture_order_score gives promotions an extra boost" =
  let pos =
    create_pos
      [ T.W_KING, T.H1; T.B_KING, T.A8; T.W_PAWN, T.E7; T.W_QUEEN, T.C4; T.B_PAWN, T.D6 ]
      T.WHITE
  in
  let promote = T.mk_move ~move_type:T.PROMOTION ~ppt:(Some T.QUEEN) T.E8 T.E7 in
  let capture_pawn = T.mk_move T.D6 T.C4 in
  assert (
    Move_picker.capture_order_score pos promote
    > Move_picker.capture_order_score pos capture_pawn)
;;

let kiwipete =
  P.from_fen "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"
  |> Stdlib.Result.get_ok
;;

let%test_unit "time budget stops an unbounded search with a legal move" =
  let start = Unix.gettimeofday () in
  let best_move, infos =
    search_with_infos ~budget:{ Time_control.soft_ms = 50; hard_ms = 100 } kiwipete 64
  in
  let elapsed = Unix.gettimeofday () -. start in
  assert (Float.(elapsed < 1.0));
  assert (List.mem (M.generate_legal kiwipete) best_move ~equal:T.equal_move);
  let last = List.last_exn infos in
  assert (last.depth >= 1 && last.depth < 64)
;;

let%test_unit "a generous budget leaves a depth-capped search unchanged" =
  let move, infos = search_with_infos kiwipete 4 in
  let budget_move, budget_infos =
    search_with_infos
      ~budget:{ Time_control.soft_ms = 600_000; hard_ms = 600_000 }
      kiwipete
      4
  in
  let last = List.last_exn infos in
  let budget_last = List.last_exn budget_infos in
  assert (T.equal_move move budget_move);
  [%test_result: int] last.depth ~expect:4;
  [%test_result: int] budget_last.depth ~expect:4;
  [%test_result: int] budget_last.nodes ~expect:last.nodes
;;
