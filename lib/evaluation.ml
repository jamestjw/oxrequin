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

(* Returns a static, purely materialistic evaluation of the position from
  the point of view of the given color. It can be divided by PawnValue to get
  an approximation of the material advantage on the board in terms of pawns. *)
let simple_eval pos color =
  let them = Types.other_colour color in
  (Types.pawn_value
   * (P.count_by_colour_and_pt pos color Types.PAWN
      - P.count_by_colour_and_pt pos them Types.PAWN))
  + (P.non_pawn_material_for_colour pos color - P.non_pawn_material_for_colour pos them)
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

let evaluate_pieces pos us =
  let them = Types.other_colour us in
  let enemy_pawns =
    BB.pawn_attacks_bb them (P.pieces_of_colour_and_pt pos them Types.PAWN)
  in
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

let evaluate pos =
  let score = P.psq_score pos in
  let simple_eval = simple_eval pos Types.WHITE in
  let tempo_score =
    match P.side_to_move pos with
    | WHITE -> tempo
    | BLACK -> Score.neg tempo
  in
  let score = Score.Infix.(score + Score.mk simple_eval simple_eval + tempo_score) in
  let score =
    Score.Infix.(
      score + evaluate_pieces pos Types.WHITE - evaluate_pieces pos Types.BLACK)
  in
  let score = interpolate score (Material.game_phase pos) Material.scale_factor_normal in
  score
;;
