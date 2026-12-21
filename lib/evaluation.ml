open Bitboard
open Base
open Position
open Types
module P = Position
module BB = Bitboard

let grain_size = 8

(* Bonus for having the side to move (modified by Joona Kiiski) *)
let tempo = Score.mk 24 11

let mobility_bonus =
  let data =
    [ (* Pawns *)
      []
    ; [ (* Knights *)
        -38, -33
      ; -25, -23
      ; -12, -13
      ; 0, -3
      ; 12, 7
      ; 25, 17
      ; 31, 22
      ; 38, 27
      ; 38, 27
      ]
    ; [ (* Bishops *)
        -25, -30
      ; -11, -16
      ; 3, -2
      ; 17, 12
      ; 31, 26
      ; 45, 40
      ; 57, 52
      ; 65, 60
      ; 71, 65
      ; 74, 69
      ; 76, 71
      ; 78, 73
      ; 79, 74
      ; 80, 75
      ; 81, 76
      ; 81, 76
      ]
    ; [ (* Rooks *)
        -20, -36
      ; -14, -19
      ; -8, -3
      ; -2, 13
      ; 4, 29
      ; 10, 46
      ; 14, 62
      ; 19, 79
      ; 23, 95
      ; 26, 106
      ; 27, 111
      ; 28, 114
      ; 29, 116
      ; 30, 117
      ; 31, 118
      ; 32, 118
      ]
    ; [ (* Queens *)
        -10, -18
      ; -8, -13
      ; -6, -7
      ; -3, -2
      ; -1, 3
      ; 1, 8
      ; 3, 13
      ; 5, 19
      ; 8, 23
      ; 10, 27
      ; 12, 32
      ; 15, 34
      ; 16, 35
      ; 17, 35
      ; 18, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ; 20, 35
      ]
    ]
  in
  List.map ~f:(fun l -> Array.of_list @@ List.map ~f:(Utils.uncurry Score.mk) l) data
  |> Array.of_list
;;

(*
   * interpolate() interpolates between a middle game and an endgame score,
 * based on game phase. It also scales the return value by a ScaleFactor array.
*)

let interpolate
      ({ mg; eg } : Score.t)
      (phase : Material.phase)
      (sf : Material.scale_factor)
  =
  assert (mg > -Types.value_infinite && mg < Types.value_infinite);
  assert (eg > -Types.value_infinite && eg < Types.value_infinite);
  assert (phase >= Material.phase_endgame && phase <= Material.phase_midgame);
  let ev = eg * sf / Material.scale_factor_normal in
  let result = ((mg * phase) + (ev * (128 - phase))) / 128 in
  (result + (grain_size / 2)) land lnot (grain_size - 1)
;;

(* ThreatenedByPawnPenalty[PieceType] contains a penalty according to which
   piece type is attacked by an enemy pawn. *)
let threatened_by_pawn_penalty =
  let data = [ 0, 0; 56, 70; 56, 70; 76, 99; 86, 118 ] in
  List.map ~f:(Utils.uncurry Score.mk) data |> Array.of_list
;;

let king_shelter_masks colour =
  Array.init 64 ~f:(fun i ->
    let king = Option.value_exn (Types.square_of_enum i) in
    let ring = BB.attacks_bb Types.KING king in
    let row = BB.bb_or_sq (BB.bb_and ring (BB.rank_bb_of_sq king)) king in
    let front = BB.shift row (Types.pawn_push_direction colour) in
    if BB.bb_is_empty front then row else front)
;;

let white_shelter_masks = king_shelter_masks Types.WHITE
let black_shelter_masks = king_shelter_masks Types.BLACK

let king_shelter_mask pos colour =
  let king = P.square_of_pt_and_colour pos Types.KING colour in
  let masks =
    if Types.equal_colour colour Types.WHITE
    then white_shelter_masks
    else black_shelter_masks
  in
  masks.(Types.square_to_enum king)
;;

let shelter_weakness pos colour front =
  let pawns = P.pieces_of_colour_and_pt pos colour Types.PAWN in
  let gaps = BB.bb_and front (BB.bb_not pawns) in
  let advanced = BB.shift gaps (Types.pawn_push_direction colour) in
  (* TODO: Tune the gap cost (3) and the credit for an advanced pawn (2) together. *)
  (3 * BB.popcount gaps) - (BB.popcount (BB.bb_and advanced pawns) * 2)
;;

let shelter_penalty pos colour =
  let front = king_shelter_mask pos colour in
  let weakness = shelter_weakness pos colour front in
  (* TODO: Fit the quadratic (3/4) and linear (4) weights across shelter strengths. *)
  let danger = (3 * weakness * weakness / 4) + (4 * weakness) in
  let queens = P.pieces_of_colour_and_pt pos (Types.other_colour colour) Types.QUEEN in
  (* TODO: Tune the quarter penalty on positions where the opponent has no queen. *)
  Score.mk (if BB.bb_not_zero queens then danger else danger / 4) 0
;;

let evaluate_pieces pos us enemy_pawns =
  let mobility_area = BB.bb_not (BB.bb_or enemy_pawns (P.pieces_of_colour pos us)) in
  let occupied = P.pieces pos in
  let queens = P.pieces_of_colour_and_pt pos us Types.QUEEN in
  let bishops = BB.bb_xor occupied queens in
  let rooks = BB.bb_xor bishops (P.pieces_of_colour_and_pt pos us Types.ROOK) in
  let[@inline always] add_piece_type score pt blockers =
    let idx = Types.piece_type_to_enum pt in
    let bonuses = mobility_bonus.(idx) in
    let penalty = threatened_by_pawn_penalty.(idx) in
    BB.fold_sq (P.pieces_of_colour_and_pt pos us pt) ~init:score ~f:(fun score sq ->
      let attacks = BB.attacks_bb_occupied pt sq blockers in
      let mobility = BB.popcount (BB.bb_and attacks mobility_area) in
      let score = Score.add score bonuses.(mobility) in
      if BB.bb_not_zero (BB.bb_and_sq enemy_pawns sq)
      then Score.sub score penalty
      else score)
  in
  let score = add_piece_type Score.zero Types.KNIGHT occupied in
  let score = add_piece_type score Types.BISHOP bishops in
  let score = add_piece_type score Types.ROOK rooks in
  add_piece_type score Types.QUEEN occupied
;;

let evaluate ~pawn_table pos =
  let pawns = Pawns.probe pawn_table pos in
  let score = P.psq_score pos in
  let material =
    P.non_pawn_material_for_colour pos Types.WHITE
    - P.non_pawn_material_for_colour pos Types.BLACK
  in
  let tempo_score =
    match P.side_to_move pos with
    | WHITE -> tempo
    | BLACK -> Score.neg tempo
  in
  let score = Score.Infix.(score + Score.mk material material + tempo_score) in
  let score =
    Score.Infix.(
      score
      + Pawns.score pawns
      + shelter_penalty pos Types.BLACK
      - shelter_penalty pos Types.WHITE
      + evaluate_pieces pos Types.WHITE (Pawns.attacks pawns Types.BLACK)
      - evaluate_pieces pos Types.BLACK (Pawns.attacks pawns Types.WHITE))
  in
  let score = interpolate score (Material.game_phase pos) Material.scale_factor_normal in
  score
;;
