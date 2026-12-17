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
