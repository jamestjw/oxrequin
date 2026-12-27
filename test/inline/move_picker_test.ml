open Base
open Requin
module P = Position.Position
module M = Movegen.MoveGen
module T = Types.Types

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
      ~hash_move:(Some hash)
      ~killer_moves:[ hash; killer ]
      ~init:[]
      ~f:(fun acc _ move -> Continue (move :: acc))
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
  let moves = M.generate_legal_for M.QUIETS pos in
  let piece move = P.moved_piece_exn pos move in
  List.iteri moves ~f:(fun i move ->
    if i % 3 = 0
    then History.update history_tbl move 3 (piece move)
    else if i % 3 = 1
    then History.penalize history_tbl move 2 (piece move));
  let score move = History.get history_tbl move (piece move) in
  let expected =
    List.stable_sort moves ~compare:(fun a b -> Int.compare (score b) (score a))
  in
  let actual =
    Move_picker.fold_until
      pos
      ~history_tbl
      ~hash_move:None
      ~killer_moves:[]
      ~init:[]
      ~f:(fun acc _ move -> Continue (move :: acc))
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
          ~hash_move:(List.last legal)
          ~killer_moves:(List.take legal 2)
          ~init:[]
          ~f:(fun acc _ move -> Continue (move :: acc))
          ~finish:Fn.id
      in
      [%test_result: string list] ~message:fen (names searched) ~expect:(names legal))
;;

let%test_unit "a cutoff skips the remaining moves and the exhaustion handler" =
  let first =
    Move_picker.fold_until
      P.from_start_pos
      ~history_tbl:(History.mk ())
      ~hash_move:None
      ~killer_moves:[ T.mk_move T.D4 T.D2 ]
      ~init:()
      ~f:(fun () _ move -> Stop (T.show_move move))
      ~finish:(fun () -> failwith "expected a cutoff")
  in
  [%test_result: string] first ~expect:"d2d4"
;;

let%test_unit "history orders rewarded quiet moves first and penalized ones last" =
  let history_tbl = History.mk () in
  History.update history_tbl (T.mk_move T.A3 T.A2) 4 T.W_PAWN;
  History.penalize history_tbl (T.mk_move T.E4 T.E2) 4 T.W_PAWN;
  let moves =
    Move_picker.fold_until
      P.from_start_pos
      ~history_tbl
      ~hash_move:None
      ~killer_moves:[]
      ~init:[]
      ~f:(fun acc _ move -> Continue (T.show_move move :: acc))
      ~finish:List.rev
  in
  [%test_result: string] (List.hd_exn moves) ~expect:"a2a3";
  [%test_result: string] (List.last_exn moves) ~expect:"e2e4"
;;
