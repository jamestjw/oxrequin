open Base
module BB = Bitboard.Bitboard
module P = Position.Position
module M = Movegen.MoveGen
module T = Types.Types

type stage =
  | Hash
  | Evasions
  | Good_captures
  | Killers
  | Quiets
  | Bad_captures
[@@deriving enum]

let stage_count = max_stage + 1

let stage_name_by_index index =
  match stage_of_enum index |> Option.value_exn with
  | Hash -> "hash"
  | Evasions -> "evasions"
  | Good_captures -> "good_caps"
  | Killers -> "killers"
  | Quiets -> "quiets"
  | Bad_captures -> "bad_caps"
;;

let capture_order_score pos move =
  let victim_value =
    match P.piece_on pos (T.move_dst move) with
    | Some piece -> T.piece_value piece
    | None -> 0
  in
  let attacker_value = P.piece_on_exn pos (T.move_src move) |> T.piece_value in
  let promotion_bonus = if T.is_promotion move then T.queen_value else 0 in
  (victim_value * 16) - attacker_value + promotion_bonus
;;

let ordered_moves_by_score moves ~score =
  match moves with
  | [] | [ _ ] -> moves
  | _ ->
    List.map moves ~f:(fun move -> move, score move)
    |> List.sort ~compare:(fun (_, s1) (_, s2) -> Int.compare s2 s1)
    |> List.map ~f:fst
;;

let order_captures pos moves =
  ordered_moves_by_score moves ~score:(capture_order_score pos)
;;

let qsearch_evasions pos = M.generate_legal_for M.EVASIONS pos |> order_captures pos

let qsearch_captures pos ~see_threshold =
  M.generate_legal_for M.CAPTURES pos
  |> List.filter ~f:(fun move ->
    match T.get_ppt move with
    | Some T.QUEEN -> true
    | Some _ -> false
    | None -> P.see_ge pos move see_threshold)
  |> order_captures pos
;;

let qsearch_checks pos =
  M.generate_legal_for M.QUIET_CHECKS pos
  |> List.filter ~f:(fun move ->
    let pt = P.moved_piece_exn pos move |> T.type_of_piece in
    BB.bb_not_zero (BB.sq_and_bb (T.move_dst move) (P.check_squares pos pt))
    && P.see_ge pos move 0)
  |> order_captures pos
;;

module Scored_move = struct
  let move_bits = 16
  let move_mask = (1 lsl move_bits) - 1
  let create (T.Move move) ~score = (score lsl move_bits) lor move
  let score scored = scored asr move_bits
  let move scored = T.Move (scored land move_mask)

  let has_lower_score scored ~than =
    let score_without_move = than land lnot move_mask in
    scored < score_without_move
  ;;
end

let insertion_sort_by_score scored_moves =
  let sorted = Array.create ~len:(List.length scored_moves) 0 in
  let rec insert i scored =
    if i > 0 && Scored_move.has_lower_score sorted.(i - 1) ~than:scored
    then (
      sorted.(i) <- sorted.(i - 1);
      insert (i - 1) scored)
    else sorted.(i) <- scored
  in
  List.iteri scored_moves ~f:insert;
  sorted
;;

let ordered_quiets pos ~history ~should_drop =
  M.generate_legal_for M.QUIETS pos
  |> List.filter_map ~f:(fun move ->
    let history_score = history move in
    if should_drop move ~history_score
    then None
    else Some (Scored_move.create move ~score:history_score))
  |> insertion_sort_by_score
;;

let fold_until
      pos
      ~history_tbl
      ~previous
      ~hash_move
      ~killer_moves
      ~init
      ~should_drop_quiet
      ~f
      ~finish
  =
  let score_piece = History.get history_tbl ~previous in
  let history move = score_piece move (P.moved_piece_exn pos move) in
  let visit ?(history_score = Fn.const 0) stage moves init ~finish =
    List.fold_until moves ~init ~finish ~f:(fun acc move ->
      f acc stage move ~history_score:(history_score move))
  in
  let is_hash move = Option.exists hash_move ~f:(T.equal_move move) in
  let capture_score move =
    let capture_history =
      History.get_capture
        history_tbl
        move
        (P.moved_piece_exn pos move)
        ~victim:(P.piece_on pos (T.move_dst move))
    in
    capture_order_score pos move + (capture_history * 89 / 100)
  in
  let good_capture move = T.is_promotion move || P.see_ge pos move 0 in
  let evasion_score move =
    if P.is_capture pos move
    then (if good_capture move then 2000000 else -2000000) + capture_score move
    else history move
  in
  let usable_killer move =
    T.move_is_ok move
    && (not (is_hash move))
    && (not (P.is_capture pos move))
    && (not (T.is_promotion move))
    && P.pseudo_legal pos move
    && P.legal pos move
  in
  let visit_quiets init ~finish =
    let scored_moves =
      ordered_quiets pos ~history ~should_drop:(should_drop_quiet init)
    in
    Array.fold_until scored_moves ~init ~finish ~f:(fun acc scored ->
      let move = Scored_move.move scored in
      if is_hash move || List.mem killer_moves move ~equal:T.equal_move
      then Continue acc
      else f acc Quiets move ~history_score:(Scored_move.score scored))
  in
  let ( let* ) stage finish = stage ~finish in
  let* acc = visit Hash (Option.to_list hash_move) init in
  if P.is_in_check pos
  then (
    let moves =
      M.generate_legal pos
      |> List.filter ~f:(Fn.non is_hash)
      |> ordered_moves_by_score ~score:evasion_score
    in
    visit Evasions moves acc ~finish)
  else (
    let good, bad =
      M.generate_legal_for M.CAPTURES pos
      |> List.fold ~init:([], []) ~f:(fun ((good, bad) as buckets) move ->
        if is_hash move
        then buckets
        else if good_capture move
        then move :: good, bad
        else good, move :: bad)
    in
    let ordered_captures = ordered_moves_by_score ~score:capture_score in
    let* acc = visit Good_captures (ordered_captures good) acc in
    let* acc =
      visit Killers (List.filter killer_moves ~f:usable_killer) acc ~history_score:history
    in
    let* acc = visit_quiets acc in
    visit Bad_captures (ordered_captures bad) acc ~finish)
;;
