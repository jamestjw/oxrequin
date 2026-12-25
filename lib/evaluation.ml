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

let bishop_pair = Score.mk 33 81
let rook_open_file = Score.mk 35 58
let rook_half_open_file = Score.mk 9 23
let minor_behind_pawn = Score.mk 24 63
let minor_attacks_major = Score.mk 78 54
let rook_attacks_queen = Score.mk 119 32
let attacks_loose_minor = Score.mk 30 50

let king_ring_attack =
  [| Score.zero
   ; Score.mk 44 28
   ; Score.mk 45 3
   ; Score.mk 50 4
   ; Score.mk 30 27
  |]
;;

let king_ring =
  Array.init 64 ~f:(fun i ->
    let king = Option.value_exn (Types.square_of_enum i) in
    BB.bb_or_sq (BB.attacks_bb Types.KING king) king)
;;

let[@inline always] add_count score (weight : Score.t) bb =
  let n = BB.popcount bb in
  Score.add score (Score.mk (n * weight.mg) (n * weight.eg))
;;

let bishop_pair_score bishops =
  if BB.popcount bishops >= 2 then bishop_pair else Score.zero
;;

let shielded_minor_score pos us minors =
  let behind = Types.pawn_push_direction (Types.other_colour us) in
  let shielded = BB.shift (P.pieces_of_pt pos Types.PAWN) behind in
  add_count Score.zero minor_behind_pawn (BB.bb_and minors shielded)
;;

let rook_file_score pos us rooks =
  if BB.bb_is_empty rooks
  then Score.zero
  else (
    let files_of pawns = BB.fill_files (Types.other_colour us) pawns in
    let closed = files_of (P.pieces_of_pt pos Types.PAWN) in
    let own_closed = files_of (P.pieces_of_colour_and_pt pos us Types.PAWN) in
    let half_open = BB.bb_and closed (BB.bb_not own_closed) in
    let score =
      add_count Score.zero rook_open_file (BB.bb_and rooks (BB.bb_not closed))
    in
    add_count score rook_half_open_file (BB.bb_and rooks half_open))
;;

type attack_context =
  { enemy_pawns : BB.t
  ; mobility_area : BB.t
  ; enemy_king_ring : BB.t
  }

let[@inline always] attack_score
                      { enemy_pawns; mobility_area; enemy_king_ring }
                      pt
                      pieces
                      ~blockers
                      ~majors
                      ~major_bonus
                      ~loose_minors
  =
  let idx = Types.piece_type_to_enum pt in
  let mobility_bonuses = mobility_bonus.(idx) in
  let pawn_threat = threatened_by_pawn_penalty.(idx) in
  let ring_bonus = king_ring_attack.(idx) in
  BB.fold_sq pieces ~init:Score.zero ~f:(fun score sq ->
    let attacks = BB.attacks_bb_occupied pt sq blockers in
    let mobility = BB.popcount (BB.bb_and attacks mobility_area) in
    let score = Score.add score mobility_bonuses.(mobility) in
    let score = add_count score ring_bonus (BB.bb_and attacks enemy_king_ring) in
    let score = add_count score major_bonus (BB.bb_and attacks majors) in
    let score = add_count score attacks_loose_minor (BB.bb_and attacks loose_minors) in
    if BB.bb_not_zero (BB.bb_and_sq enemy_pawns sq)
    then Score.sub score pawn_threat
    else score)
;;

let evaluate_pieces pos us enemy_pawns =
  let them = Types.other_colour us in
  let ours pt = P.pieces_of_colour_and_pt pos us pt in
  let theirs pt = P.pieces_of_colour_and_pt pos them pt in
  let knights = ours Types.KNIGHT in
  let bishops = ours Types.BISHOP in
  let rooks = ours Types.ROOK in
  let queens = ours Types.QUEEN in
  let minors = BB.bb_or knights bishops in
  let enemy_queens = theirs Types.QUEEN in
  let enemy_majors = BB.bb_or enemy_queens (theirs Types.ROOK) in
  let enemy_minors = BB.bb_or (theirs Types.KNIGHT) (theirs Types.BISHOP) in
  let loose_minors = BB.bb_and enemy_minors (BB.bb_not enemy_pawns) in
  let occupied = P.pieces pos in
  let through_queens = BB.bb_xor occupied queens in
  let through_majors = BB.bb_xor through_queens rooks in
  let enemy_king = P.square_of_pt_and_colour pos Types.KING them in
  let context =
    { enemy_pawns
    ; mobility_area = BB.bb_not (BB.bb_or enemy_pawns (P.pieces_of_colour pos us))
    ; enemy_king_ring = king_ring.(Types.square_to_enum enemy_king)
    }
  in
  Score.Infix.(
    bishop_pair_score bishops
    + shielded_minor_score pos us minors
    + rook_file_score pos us rooks
    + attack_score
        context
        Types.KNIGHT
        knights
        ~blockers:occupied
        ~majors:enemy_majors
        ~major_bonus:minor_attacks_major
        ~loose_minors
    + attack_score
        context
        Types.BISHOP
        bishops
        ~blockers:through_queens
        ~majors:enemy_majors
        ~major_bonus:minor_attacks_major
        ~loose_minors
    + attack_score
        context
        Types.ROOK
        rooks
        ~blockers:through_majors
        ~majors:enemy_queens
        ~major_bonus:rook_attacks_queen
        ~loose_minors
    + attack_score
        context
        Types.QUEEN
        queens
        ~blockers:occupied
        ~majors:BB.empty
        ~major_bonus:Score.zero
        ~loose_minors:BB.empty)
;;

let passer_own_king = Score.mk 3 (-9)
let passer_enemy_king = Score.mk 4 18
let passer_blocked = Score.mk (-56) (-13)

let passer_score pos us passed =
  let them = Types.other_colour us in
  let own_king = P.square_of_pt_and_colour pos Types.KING us in
  let enemy_king = P.square_of_pt_and_colour pos Types.KING them in
  let passed = BB.bb_and passed (P.pieces_of_colour pos us) in
  BB.fold_sq passed ~init:Score.zero ~f:(fun score sq ->
    let advance = Types.rank_to_enum (Types.relative_rank_of_sq us sq) - 2 in
    if advance < 1
    then score
    else (
      let next = BB.shift (BB.square_bb sq) (Types.pawn_push_direction us) in
      let next_sq = BB.bb_to_square next in
      let own = advance * BB.sq_distance next_sq own_king in
      let enemy = advance * BB.sq_distance next_sq enemy_king in
      let score =
        Score.add
          score
          (Score.mk
             ((own * passer_own_king.mg) + (enemy * passer_enemy_king.mg))
             ((own * passer_own_king.eg) + (enemy * passer_enemy_king.eg)))
      in
      if BB.bb_not_zero (BB.bb_and next (P.pieces pos))
      then Score.add score passer_blocked
      else score))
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
      - evaluate_pieces pos Types.BLACK (Pawns.attacks pawns Types.WHITE)
      + passer_score pos Types.WHITE (Pawns.passed pawns)
      - passer_score pos Types.BLACK (Pawns.passed pawns))
  in
  let score = interpolate score (Material.game_phase pos) Material.scale_factor_normal in
  score
;;
