open Base
module BB = Bitboard.Bitboard
module P = Position.Position
module T = Types.Types
module UInt64 = U64.UInt64

(* Fitted with fixed pawn square values. The combined score must increase
   from the sixth to the seventh rank on every file in both phases. *)
let passed_bonus =
  [| Score.zero
   ; Score.mk (-63) 31
   ; Score.mk (-88) 23
   ; Score.mk (-76) 61
   ; Score.mk 17 88
   ; Score.mk 120 40
   ; Score.mk 123 (-40)
   ; Score.zero
  |]
;;

let passed_pawns us ours ~all ~enemy_attacks =
  let backward = T.other_colour us in
  let blocked = BB.bb_or enemy_attacks (BB.shift all (T.pawn_push_direction backward)) in
  BB.bb_and ours (BB.bb_not (BB.fill_files backward blocked))
;;

let passed_score us pawns =
  BB.fold_sq pawns ~init:Score.zero ~f:(fun score sq ->
    let rank = T.rank_to_enum (T.relative_rank_of_sq us sq) in
    Score.add score passed_bonus.(rank))
;;

type entry =
  #{ key : int64_u
   ; white_attacks : int64_u
   ; black_attacks : int64_u
   ; mg : int
   ; eg : int
   ; occupied : bool
   }

let score entry = Score.mk entry.#mg entry.#eg

let attacks entry = function
  | T.WHITE -> BB.box entry.#white_attacks
  | T.BLACK -> BB.box entry.#black_attacks
;;

let evaluate pos =
  let white = P.pieces_of_colour_and_pt pos T.WHITE T.PAWN in
  let black = P.pieces_of_colour_and_pt pos T.BLACK T.PAWN in
  let white_attacks = BB.pawn_attacks_bb T.WHITE white in
  let black_attacks = BB.pawn_attacks_bb T.BLACK black in
  let all = BB.bb_or white black in
  let white_passed = passed_pawns T.WHITE white ~all ~enemy_attacks:black_attacks in
  let black_passed = passed_pawns T.BLACK black ~all ~enemy_attacks:white_attacks in
  let passed =
    Score.sub (passed_score T.WHITE white_passed) (passed_score T.BLACK black_passed)
  in
  let material = T.pawn_value * (BB.popcount white - BB.popcount black) in
  #{ key = UInt64.unbox (P.pawn_key pos)
   ; white_attacks = BB.unbox white_attacks
   ; black_attacks = BB.unbox black_attacks
   ; mg = material + passed.mg
   ; eg = material + passed.eg
   ; occupied = true
   }
;;

type table = entry array

external make : int -> entry -> table = "%makearray_dynamic"
external get : table -> int -> entry = "%array_safe_get"
external set : table -> int -> entry -> unit = "%array_safe_set"

let size = 1024

let create () =
  make size
    #{ key = #0L
     ; white_attacks = #0L
     ; black_attacks = #0L
     ; mg = 0
     ; eg = 0
     ; occupied = false
     }
;;

let probe table pos =
  let key = P.pawn_key pos in
  let index = UInt64.to_int key land (size - 1) in
  let slot = get table index in
  if slot.#occupied && UInt64.equal (UInt64.box slot.#key) key
  then slot
  else (
    let entry = evaluate pos in
    set table index entry;
    entry)
;;
