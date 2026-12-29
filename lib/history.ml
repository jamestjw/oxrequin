open Base
module T = Types.Types
module Bytes = Stdlib.Bytes

type t =
  { by_move : int array
  ; by_reply : Bytes.t
  ; by_follow_up : Bytes.t
  ; by_capture : int array
  }

type previous_move = int

let moves_per_piece = 64 * 64
let piece_count = List.length T.all_pieces
let piece_destinations = piece_count * 64
let bytes_per_score = 2
let victim_count = piece_count + 1

let continuation_table () =
  Bytes.make (piece_destinations * piece_destinations * bytes_per_score) '\000'
;;

let mk () =
  { by_move = Array.create ~len:(piece_count * moves_per_piece) 0
  ; by_reply = continuation_table ()
  ; by_follow_up = continuation_table ()
  ; by_capture = Array.create ~len:(piece_destinations * victim_count) 0
  }
;;

let index (T.Move data) piece =
  (T.piece_to_enum piece * moves_per_piece) + (data land (moves_per_piece - 1))
;;

let piece_destination (T.Move data) piece = (T.piece_to_enum piece * 64) + (data land 63)
let slot_bits = 10
let empty_slot = (1 lsl slot_bits) - 1
let no_previous_move = (empty_slot lsl slot_bits) lor empty_slot
let last_move previous = previous land empty_slot
let move_before previous = previous lsr slot_bits
let push previous slot = (last_move previous lsl slot_bits) lor slot
let after_move previous move piece = push previous (piece_destination move piece)
let after_null_move previous = push previous empty_slot

let continuation_offset slot move piece =
  ((slot * piece_destinations) + piece_destination move piece) * bytes_per_score
;;

let capture_index move piece victim =
  (piece_destination move piece * victim_count)
  + Option.value_map victim ~default:piece_count ~f:T.piece_to_enum
;;

let limit = 16000
let max_bonus = 4200
let bonus depth = Int.min max_bonus ((16 * depth * depth) + (128 * (depth - 1)))
let reward depth = bonus depth * 131 / 100
let penalty depth = -(bonus depth * 157 / 100)
let blend score change = score + change - (score * Int.abs change / limit)

let adjust table ~previous move piece change =
  let adjust_continuation continuation slot =
    if slot <> empty_slot
    then (
      let offset = continuation_offset slot move piece in
      let score = Bytes.get_int16_ne continuation offset in
      Bytes.set_int16_ne continuation offset (blend score change))
  in
  let i = index move piece in
  table.by_move.(i) <- blend table.by_move.(i) change;
  adjust_continuation table.by_reply (last_move previous);
  adjust_continuation table.by_follow_up (move_before previous)
;;

let update table ~previous move depth piece =
  adjust table ~previous move piece (reward depth)
;;

let penalize table ~previous move depth piece =
  adjust table ~previous move piece (penalty depth)
;;

let adjust_capture table move piece ~victim change =
  let i = capture_index move piece victim in
  table.by_capture.(i) <- blend table.by_capture.(i) change
;;

let update_capture table move depth piece ~victim =
  adjust_capture table move piece ~victim (reward depth)
;;

let penalize_capture table move depth piece ~victim =
  adjust_capture table move piece ~victim (penalty depth)
;;

let get table ~previous move piece =
  let continuation table slot =
    if slot = empty_slot
    then 0
    else Bytes.get_int16_ne table (continuation_offset slot move piece)
  in
  table.by_move.(index move piece)
  + (continuation table.by_reply (last_move previous) * 127 / 100)
  + (continuation table.by_follow_up (move_before previous) * 65 / 100)
;;

let get_capture table move piece ~victim =
  table.by_capture.(capture_index move piece victim)
;;
