open Base
open Requin
module P = Position.Position
module U = U64.UInt64

let with_rule50 rule50 =
  P.from_fen
    (Printf.sprintf "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - %d 1" rule50)
  |> Stdlib.Result.get_ok
;;

let%test_unit "FEN halfmove clocks survive absent castling rights" =
  List.iter [ "-"; "KQkq" ] ~f:(fun castling ->
    List.iter [ 0; 14; 22; 54; 94; 99 ] ~f:(fun rule50 ->
      let fen =
        Printf.sprintf
          "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR b %s - %d 42"
          castling
          rule50
      in
      let pos = P.from_fen fen |> Stdlib.Result.get_ok in
      [%test_result: int] (P.rule50_count pos) ~expect:rule50;
      [%test_result: int] (P.game_ply pos) ~expect:83))
;;

let%test_unit "rule50 mixing preserves keys below the threshold and buckets above it" =
  List.iter
    [ false, [ 0; 13 ], [ [ 14; 21 ]; [ 22; 29 ]; [ 30; 37 ]; [ 94; 99 ] ]
    ; true, [ 0; 12 ], [ [ 13; 20 ]; [ 21; 28 ]; [ 29; 36 ]; [ 93; 100 ] ]
    ]
    ~f:(fun (after_move, unadjusted_clocks, buckets) ->
      List.iter
        [ U.zero; U.one; U.max_int; U.of_string "0x123456789abcdef0" ]
        ~f:(fun key ->
          let adjusted rule50 = P.adjust_key50 (with_rule50 rule50) after_move key in
          List.iter unadjusted_clocks ~f:(fun rule50 ->
            [%test_result: int64] (adjusted rule50) ~expect:key);
          let bucket_keys =
            List.map buckets ~f:(fun clocks ->
              let bucket_key = adjusted (List.hd_exn clocks) in
              List.iter clocks ~f:(fun rule50 ->
                [%test_result: int64] (adjusted rule50) ~expect:bucket_key);
              bucket_key)
          in
          [%test_result: int]
            (List.dedup_and_sort (key :: bucket_keys) ~compare:Int64.compare
             |> List.length)
            ~expect:(1 + List.length buckets)))
;;

let%test_unit "rule50 mixing distinguishes single-bit input variations" =
  List.iter [ 14; 22; 54; 94 ] ~f:(fun rule50 ->
    let pos = with_rule50 rule50 in
    List.iter
      [ U.zero; U.max_int; U.of_string "0x123456789abcdef0" ]
      ~f:(fun key ->
        let inputs =
          key :: List.init 64 ~f:(fun bit -> U.logxor key (U.shift_left U.one bit))
        in
        let outputs = List.map inputs ~f:(P.adjust_key50 pos false) in
        [%test_result: int]
          (List.dedup_and_sort outputs ~compare:Int64.compare |> List.length)
          ~expect:(List.length inputs)))
;;

let%test_unit "position keys distinguish rule50 buckets" =
  let key rule50 = P.key (with_rule50 rule50) in
  [%test_result: int64] (key 13) ~expect:(key 0);
  [%test_result: int64] (key 21) ~expect:(key 14);
  [%test_result: int64] (key 29) ~expect:(key 22);
  [%test_result: int]
    (List.map [ 0; 14; 22; 30; 94 ] ~f:key
     |> List.dedup_and_sort ~compare:Int64.compare
     |> List.length)
    ~expect:5
;;

let%test_unit "the prefetched key is the key after an ordinary move" =
  List.iter [ 0; 13; 21 ] ~f:(fun rule50 ->
    let pos =
      Printf.sprintf
        "r2q1rk1/pp2bppp/2n1bn2/3p4/3N4/1BN1B3/PPP2PPP/R2Q1RK1 w - - %d 1"
        rule50
      |> P.from_fen
      |> Stdlib.Result.get_ok
    in
    let is_capture = P.is_capture pos in
    let moves =
      Movegen.MoveGen.generate_legal pos
      |> List.filter ~f:(fun move ->
        is_capture move || not (P.is_pawn (P.moved_piece_exn pos move)))
    in
    assert (List.exists moves ~f:is_capture);
    List.iter moves ~f:(fun move ->
      [%test_result: int64]
        (P.prefetch_key pos move)
        ~expect:(P.key (P.do_move' pos move))))
;;
