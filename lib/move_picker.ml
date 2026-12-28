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
  List.map moves ~f:(fun move -> move, score move)
  |> List.sort ~compare:(fun (_, s1) (_, s2) -> Int.compare s2 s1)
  |> List.map ~f:fst
;;

let order_captures pos moves =
  match moves with
  | [] | [ _ ] -> moves
  | _ -> ordered_moves_by_score moves ~score:(capture_order_score pos)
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

let move_bits = 16
let pack score (T.Move move) = (score lsl move_bits) lor move
let packed_score packed = packed asr move_bits
let packed_move packed = T.Move (packed land ((1 lsl move_bits) - 1))

let visit_quiets moves ~keep ~score ~f init ~finish =
  let ordered = Array.create ~len:(List.length moves) 0 in
  let rec insert i value packed =
    if i > 0 && packed_score ordered.(i - 1) < value
    then (
      ordered.(i) <- ordered.(i - 1);
      insert (i - 1) value packed)
    else ordered.(i) <- packed
  in
  let rec fill count = function
    | [] -> count
    | move :: rest when keep move ->
      let value = score move in
      insert count value (pack value move);
      fill (count + 1) rest
    | _ :: rest -> fill count rest
  in
  let count = fill 0 moves in
  let rec visit i acc =
    if i = count
    then finish acc
    else (
      match f acc Quiets (packed_move ordered.(i)) with
      | Continue_or_stop.Continue next -> visit (i + 1) next
      | Stop result -> result)
  in
  visit 0 init
;;

let fold_until pos ~history_tbl ~hash_move ~killer_moves ~init ~f ~finish =
  let visit stage moves init ~finish =
    List.fold_until moves ~init ~f:(fun acc move -> f acc stage move) ~finish
  in
  let is_hash move = Option.exists hash_move ~f:(T.equal_move move) in
  let good_capture move = T.is_promotion move || P.see_ge pos move 0 in
  let history move = History.get history_tbl move (P.moved_piece_exn pos move) in
  let evasion_score move =
    if P.is_capture pos move
    then (if good_capture move then 2000000 else -2000000) + capture_order_score pos move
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
  let quiet move =
    (not (is_hash move)) && not (List.mem killer_moves move ~equal:T.equal_move)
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
    let* acc = visit Good_captures (order_captures pos good) acc in
    let* acc = visit Killers (List.filter killer_moves ~f:usable_killer) acc in
    let quiets = M.generate_legal_for M.QUIETS pos in
    let* acc = visit_quiets quiets ~keep:quiet ~score:history ~f acc in
    visit Bad_captures (order_captures pos bad) acc ~finish)
;;
