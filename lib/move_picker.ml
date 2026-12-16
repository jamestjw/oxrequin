open Base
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
  List.map moves ~f:(fun move -> move, score move)
  |> List.sort ~compare:(fun (_, s1) (_, s2) -> Int.compare s2 s1)
  |> List.map ~f:fst
;;

let order_captures pos moves =
  ordered_moves_by_score moves ~score:(capture_order_score pos)
;;

let fold_until pos ~history_tbl ~hash_move ~killer_moves ~init ~f ~finish =
  let visit stage moves init ~finish =
    List.fold_until moves ~init ~f:(fun acc move -> f acc stage move) ~finish
  in
  let is_hash move = Option.exists hash_move ~f:(T.equal_move move) in
  let good_capture move = T.is_promotion move || P.see_ge pos move 1 in
  let history move = History.get history_tbl move (P.moved_piece_exn pos move) in
  let evasion_score move =
    if P.is_capture pos move
    then (if good_capture move then 2000000 else -2000000) + capture_order_score pos move
    else history move
  in
  let usable_killer move =
    T.move_is_ok move
    && not (is_hash move)
    && (not (P.is_capture pos move))
    && (not (T.is_promotion move))
    && P.pseudo_legal pos move
    && P.legal pos move
  in
  let quiet move =
    (not (P.is_capture pos move))
    && not (is_hash move)
    && not (List.mem killer_moves move ~equal:T.equal_move)
  in
  visit Hash (Option.to_list hash_move) init ~finish:(fun acc ->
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
      let bad = order_captures pos bad in
      let visit_quiets acc =
        let moves =
          M.generate_legal pos
          |> List.filter ~f:quiet
          |> ordered_moves_by_score ~score:history
        in
        visit Quiets moves acc ~finish:(fun acc -> visit Bad_captures bad acc ~finish)
      in
      visit Good_captures (order_captures pos good) acc ~finish:(fun acc ->
        visit Killers (List.filter killer_moves ~f:usable_killer) acc ~finish:visit_quiets)))
;;
