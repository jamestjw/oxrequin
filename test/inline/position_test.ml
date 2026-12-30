open Base
open Requin
module P = Position.Position
module M = Movegen.MoveGen
module T = Types.Types
module BB = Bitboard.Bitboard

let piece_char = function
  | T.W_PAWN -> 'P'
  | W_KNIGHT -> 'N'
  | W_BISHOP -> 'B'
  | W_ROOK -> 'R'
  | W_QUEEN -> 'Q'
  | W_KING -> 'K'
  | B_PAWN -> 'p'
  | B_KNIGHT -> 'n'
  | B_BISHOP -> 'b'
  | B_ROOK -> 'r'
  | B_QUEEN -> 'q'
  | B_KING -> 'k'
;;

let rec compress = function
  | [] -> ""
  | None :: _ as squares ->
    let empty, rest = List.split_while squares ~f:Option.is_none in
    Int.to_string (List.length empty) ^ compress rest
  | Some piece :: rest -> String.of_char (piece_char piece) ^ compress rest
;;

let castling_char pos right =
  if P.can_castle pos right
  then (
    let file = P.castling_rook_square pos right |> Stdlib.Option.get |> T.file_of_sq in
    let letter = Char.of_int_exn (Char.to_int 'A' + T.file_to_enum file) in
    match right with
    | T.WHITE_OO | WHITE_OOO -> String.of_char letter
    | BLACK_OO | BLACK_OOO -> String.of_char (Char.lowercase letter))
  else ""
;;

let fen pos =
  let rows =
    List.rev_map T.all_ranks ~f:(fun rank ->
      List.map T.all_files ~f:(fun file -> P.piece_on pos (T.mk_square ~file ~rank))
      |> compress)
  in
  let castling =
    List.map T.all_castling_rights ~f:(castling_char pos) |> String.concat ~sep:""
  in
  Printf.sprintf
    "%s %s %s %s %d 1"
    (String.concat ~sep:"/" rows)
    (if P.is_white_to_move pos then "w" else "b")
    (if String.is_empty castling then "-" else castling)
    (match P.ep_square pos with
     | None -> "-"
     | Some sq -> String.lowercase (T.show_square sq))
    (P.rule50_count pos)
;;

let check_against_fresh_position ~chess960 pos =
  P.assert_consistent pos;
  let fen = fen pos in
  let fresh = P.from_fen ~chess960 fen |> Stdlib.Result.get_ok in
  let same_key name f =
    [%test_result: int64] ~message:(name ^ " in " ^ fen) (f pos) ~expect:(f fresh)
  in
  let same_squares name f = same_key name (fun pos -> BB.to_int64 (f pos)) in
  let same_number name f =
    [%test_result: int] ~message:(name ^ " in " ^ fen) (f pos) ~expect:(f fresh)
  in
  same_key "key" P.key;
  same_key "pawn key" P.pawn_key;
  same_key "material key" P.material_key;
  same_squares "checkers" P.checkers;
  same_number "midgame score" (fun pos -> (P.psq_score pos).mg);
  same_number "endgame score" (fun pos -> (P.psq_score pos).eg);
  List.iter [ T.WHITE; BLACK ] ~f:(fun colour ->
    same_number "non-pawn key" (fun pos -> P.non_pawn_key pos colour);
    same_number "material" (fun pos -> P.non_pawn_material_for_colour pos colour);
    same_squares "colour" (fun pos -> P.pieces_of_colour pos colour);
    same_squares "blockers" (fun pos -> P.blockers_for_king pos colour);
    same_squares "pinners" (fun pos -> P.pinners pos colour));
  List.iter T.all_piece_types ~f:(fun pt ->
    same_squares "pieces" (fun pos -> P.pieces_of_pt pos pt);
    same_squares "check squares" (fun pos -> P.check_squares pos pt))
;;

let starts =
  [ false, "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
  ; false, "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"
  ; false, "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1"
  ; false, "n1n5/PPPk4/8/8/8/8/4Kppp/5N1N b - - 0 1"
  ; true, "5rkr/8/8/8/8/8/8/5RKR w HFhf - 0 1"
  ; true, "bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w HFhf - 2 9"
  ; true, "1k6/8/8/8/8/8/8/4KR1R w F - 0 1"
  ; true, "4k3/8/8/8/8/8/8/qR1K4 w B - 0 1"
  ; false, "8/8/8/8/8/8/8/k3K2R w K - 0 1"
  ; false, "2b4k/8/8/3pP3/8/7K/8/8 w - d6 0 1"
  ]
;;

let%test_unit "every move and null move leaves the same state as loading the position" =
  let random = Random.State.make [| 126 |] in
  let castles = ref 0 in
  let promotions = ref 0 in
  let en_passants = ref 0 in
  let rec play ~chess960 pos plies =
    let moves = M.generate_legal pos in
    List.iter moves ~f:(fun move ->
      (match T.get_move_type move with
       | CASTLING -> Int.incr castles
       | PROMOTION -> Int.incr promotions
       | EN_PASSANT -> Int.incr en_passants
       | NORMAL -> ());
      check_against_fresh_position ~chess960 (P.do_move' pos move));
    if not (P.is_in_check pos)
    then check_against_fresh_position ~chess960 (P.do_null_move pos);
    if plies > 0 && not (List.is_empty moves)
    then
      play
        ~chess960
        (P.do_move' pos (List.random_element_exn ~random_state:random moves))
        (plies - 1)
  in
  List.iter starts ~f:(fun (chess960, fen) ->
    let pos = P.from_fen ~chess960 fen |> Stdlib.Result.get_ok in
    for _ = 1 to 8 do
      play ~chess960 pos 30
    done);
  assert (!castles > 0 && !promotions > 0 && !en_passants > 0)
;;

let%test_unit "a move is pseudo-legal and legal exactly when it is generated" =
  let random = Random.State.make [| 126 |] in
  let check pos =
    let is_canonical (T.Move bits as move) =
      T.move_is_ok move && (T.is_promotion move || bits land 0x3000 = 0)
    in
    let accepted =
      List.range 0 0x10000
      |> List.map ~f:(fun bits -> T.Move bits)
      |> List.filter ~f:(fun move ->
        is_canonical move && P.pseudo_legal pos move && P.legal pos move)
    in
    let names moves =
      List.map moves ~f:(fun move ->
        T.show_move_type (T.get_move_type move) ^ " " ^ T.show_move move)
      |> List.sort ~compare:String.compare
    in
    [%test_result: string list]
      ~message:(fen pos)
      (names accepted)
      ~expect:(names (M.generate_legal pos))
  in
  let rec play pos plies =
    check pos;
    let moves = M.generate_legal pos in
    if plies > 0 && not (List.is_empty moves)
    then
      play
        (P.do_move' pos (List.random_element_exn ~random_state:random moves))
        (plies - 1)
  in
  List.iter starts ~f:(fun (chess960, fen) ->
    play (P.from_fen ~chess960 fen |> Stdlib.Result.get_ok) 40)
;;
