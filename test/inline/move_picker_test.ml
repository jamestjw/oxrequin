open Base
open Requin
module P = Position.Position
module M = Movegen.MoveGen
module T = Types.Types

let keep_every_quiet _ _ ~history_score:_ = false

let%test_unit "quiescence selects safe direct checks" =
  let checks fen =
    P.from_fen fen
    |> Stdlib.Result.get_ok
    |> Move_picker.qsearch_checks
    |> List.map ~f:T.show_move
  in
  let queen = checks "7k/5Q2/8/8/8/8/8/K7 w - - 0 1" in
  assert (List.mem queen "f7f8" ~equal:String.equal);
  assert (not (List.mem queen "f7g7" ~equal:String.equal));
  let discovery = checks "4k3/8/8/8/8/8/4N3/K3R3 w - - 0 1" in
  assert (not (List.mem discovery "e2c3" ~equal:String.equal))
;;

let%test_unit "a hash move that is also a killer is searched first and only once" =
  let pos = P.from_start_pos in
  let hash = T.mk_move T.E4 T.E2 in
  let killer = T.mk_move T.D4 T.D2 in
  let moves =
    Move_picker.fold_until
      pos
      ~history_tbl:(History.mk ())
      ~previous:History.no_previous_move
      ~hash_move:(Some hash)
      ~killer_moves:[ hash; killer ]
      ~init:[]
      ~should_drop_quiet:keep_every_quiet
      ~f:(fun acc _ move ~history_score:_ -> Continue (move :: acc))
      ~finish:List.rev
  in
  [%test_result: string list]
    (List.take moves 2 |> List.map ~f:T.show_move)
    ~expect:[ "e2e4"; "d2d4" ];
  let names moves = List.map moves ~f:T.show_move |> List.sort ~compare:String.compare in
  [%test_result: string list] (names moves) ~expect:(names (M.generate_legal pos))
;;

let%test_unit "quiet moves retain generation order on equal history scores" =
  let pos = P.from_start_pos in
  let history_tbl = History.mk () in
  let previous = History.no_previous_move in
  let moves = M.generate_legal_for M.QUIETS pos in
  let piece move = P.moved_piece_exn pos move in
  List.iteri moves ~f:(fun i move ->
    if i % 3 = 0
    then History.update history_tbl ~previous move 3 (piece move)
    else if i % 3 = 1
    then History.penalize history_tbl ~previous move 2 (piece move));
  let score move = History.get history_tbl ~previous move (piece move) in
  let expected =
    List.stable_sort moves ~compare:(fun a b -> Int.compare (score b) (score a))
  in
  let actual =
    Move_picker.fold_until
      pos
      ~history_tbl
      ~previous
      ~hash_move:None
      ~killer_moves:[]
      ~init:[]
      ~should_drop_quiet:keep_every_quiet
      ~f:(fun acc _ move ~history_score:_ -> Continue (move :: acc))
      ~finish:List.rev
  in
  assert (List.equal T.equal_move expected actual)
;;

let%test_unit "every legal move is searched once" =
  List.iter
    [ "8/P6k/8/8/8/8/6p1/K7 w - - 0 1"
    ; "1n5k/P7/8/8/8/8/6p1/K7 w - - 0 1"
    ; "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"
    ; "rnbqkbnr/ppp1p1pp/8/3pPp2/8/8/PPPP1PPP/RNBQKBNR w KQkq f6 0 3"
    ; "4k3/8/8/8/7b/8/3P4/4K2R w K - 0 1"
    ]
    ~f:(fun fen ->
      let pos = P.from_fen fen |> Stdlib.Result.get_ok in
      let legal = M.generate_legal pos in
      let names moves =
        List.map moves ~f:T.show_move |> List.sort ~compare:String.compare
      in
      let searched =
        Move_picker.fold_until
          pos
          ~history_tbl:(History.mk ())
          ~previous:History.no_previous_move
          ~hash_move:(List.last legal)
          ~killer_moves:(List.take legal 2)
          ~init:[]
          ~should_drop_quiet:keep_every_quiet
          ~f:(fun acc _ move ~history_score:_ -> Continue (move :: acc))
          ~finish:Fn.id
      in
      [%test_result: string list] ~message:fen (names searched) ~expect:(names legal))
;;

let%test_unit "a cutoff skips the remaining moves and the exhaustion handler" =
  let first =
    Move_picker.fold_until
      P.from_start_pos
      ~history_tbl:(History.mk ())
      ~previous:History.no_previous_move
      ~hash_move:None
      ~killer_moves:[ T.mk_move T.D4 T.D2 ]
      ~init:()
      ~should_drop_quiet:keep_every_quiet
      ~f:(fun () _ move ~history_score:_ -> Stop (T.show_move move))
      ~finish:(fun () -> failwith "expected a cutoff")
  in
  [%test_result: string] first ~expect:"d2d4"
;;

let%test_unit "history orders rewarded quiet moves first and penalized ones last" =
  let history_tbl = History.mk () in
  let previous = History.no_previous_move in
  History.update history_tbl ~previous (T.mk_move T.A3 T.A2) 4 T.W_PAWN;
  History.penalize history_tbl ~previous (T.mk_move T.E4 T.E2) 4 T.W_PAWN;
  let moves =
    Move_picker.fold_until
      P.from_start_pos
      ~history_tbl
      ~previous
      ~hash_move:None
      ~killer_moves:[]
      ~init:[]
      ~should_drop_quiet:keep_every_quiet
      ~f:(fun acc _ move ~history_score:_ -> Continue (T.show_move move :: acc))
      ~finish:List.rev
  in
  [%test_result: string] (List.hd_exn moves) ~expect:"a2a3";
  [%test_result: string] (List.last_exn moves) ~expect:"e2e4"
;;

let%test_unit "a rewarded reply is preferred only after the move it answered" =
  let history_tbl = History.mk () in
  let after_e5 =
    History.after_move History.no_previous_move (T.mk_move T.E5 T.E7) T.B_PAWN
  in
  let after_c5 =
    History.after_move History.no_previous_move (T.mk_move T.C5 T.C7) T.B_PAWN
  in
  let knight = T.mk_move T.F3 T.G1 in
  let pawn = T.mk_move T.C3 T.C2 in
  History.update history_tbl ~previous:after_e5 knight 4 T.W_KNIGHT;
  History.update history_tbl ~previous:after_c5 pawn 4 T.W_PAWN;
  let first_move previous =
    Move_picker.fold_until
      P.from_start_pos
      ~history_tbl
      ~previous
      ~hash_move:None
      ~killer_moves:[]
      ~init:()
      ~should_drop_quiet:keep_every_quiet
      ~f:(fun () _ move ~history_score:_ -> Stop (T.show_move move))
      ~finish:(fun () -> failwith "expected a move")
  in
  [%test_result: string] (first_move after_e5) ~expect:"g1f3";
  [%test_result: string] (first_move after_c5) ~expect:"c2c3"
;;

let%test_unit "a rewarded follow-up is preferred only after the side's own earlier move" =
  let history_tbl = History.mk () in
  let black_reply = T.mk_move T.E5 T.E7 in
  let after own_move piece =
    let previous = History.after_move History.no_previous_move own_move piece in
    History.after_move previous black_reply T.B_PAWN
  in
  let after_e4 = after (T.mk_move T.E4 T.E2) T.W_PAWN in
  let after_nc3 = after (T.mk_move T.C3 T.B1) T.W_KNIGHT in
  let knight = T.mk_move T.F3 T.G1 in
  History.update history_tbl ~previous:after_e4 knight 4 T.W_KNIGHT;
  let score previous = History.get history_tbl ~previous knight T.W_KNIGHT in
  assert (score after_e4 > score after_nc3);
  assert (score after_nc3 > score History.no_previous_move)
;;

let%test_unit "capture history orders captures of equal victims" =
  let pos = P.from_fen "4k3/8/8/2p1p3/1P3P2/8/8/4K3 w - - 0 1" |> Stdlib.Result.get_ok in
  let history_tbl = History.mk () in
  let first_capture () =
    Move_picker.fold_until
      pos
      ~history_tbl
      ~previous:History.no_previous_move
      ~hash_move:None
      ~killer_moves:[]
      ~init:()
      ~should_drop_quiet:keep_every_quiet
      ~f:(fun () _ move ~history_score:_ -> Stop (T.show_move move))
      ~finish:(fun () -> failwith "expected a capture")
  in
  let prefer rewarded penalized =
    History.update_capture history_tbl rewarded 8 T.W_PAWN ~victim:(Some T.B_PAWN);
    History.penalize_capture history_tbl penalized 8 T.W_PAWN ~victim:(Some T.B_PAWN)
  in
  let bxc5 = T.mk_move T.C5 T.B4 in
  let fxe5 = T.mk_move T.E5 T.F4 in
  prefer bxc5 fxe5;
  [%test_result: string] (first_capture ()) ~expect:"b4c5";
  prefer fxe5 bxc5;
  prefer fxe5 bxc5;
  [%test_result: string] (first_capture ()) ~expect:"f4e5"
;;

let%test_unit "a dropped quiet move is not visited but killers and captures are" =
  let pos =
    P.from_fen "rnbqkbnr/ppp1pppp/8/3p4/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2"
    |> Stdlib.Result.get_ok
  in
  let killer = T.mk_move T.D4 T.D2 in
  let moves =
    Move_picker.fold_until
      pos
      ~history_tbl:(History.mk ())
      ~previous:History.no_previous_move
      ~hash_move:None
      ~killer_moves:[ killer ]
      ~init:[]
      ~should_drop_quiet:(fun _ move ~history_score:_ ->
        not (T.equal_square (T.move_dst move) T.A3))
      ~f:(fun acc _ move ~history_score:_ -> Continue (move :: acc))
      ~finish:List.rev
  in
  [%test_result: string list]
    (List.map moves ~f:T.show_move |> List.sort ~compare:String.compare)
    ~expect:(List.sort ~compare:String.compare [ "e4d5"; "d2d4"; "a2a3"; "b1a3" ])
;;
