open Base
module T = Types.Types
module Bytes = Stdlib.Bytes

let piece_count = List.length T.all_pieces
let piece_destinations = piece_count * 64
let piece_destination (T.Move data) piece = (T.piece_to_enum piece * 64) + (data land 63)

module Score = struct
  let limit = 16000
  let max_bonus = 4200
  let bonus depth = Int.min max_bonus ((16 * depth * depth) + (128 * (depth - 1)))
  let reward depth = bonus depth * 131 / 100
  let penalty depth = -(bonus depth * 157 / 100)
  let blend score change = score + change - (score * Int.abs change / limit)
end

module Previous = struct
  type t = int

  let slot_bits = 10
  let empty_slot = (1 lsl slot_bits) - 1
  let none = (empty_slot lsl slot_bits) lor empty_slot
  let last previous = previous land empty_slot
  let before_last previous = previous lsr slot_bits
  let push previous slot = (last previous lsl slot_bits) lor slot
  let after_move previous move piece = push previous (piece_destination move piece)
  let after_null_move previous = push previous empty_slot
end

module By_move = struct
  type t = int array

  let moves_per_piece = 64 * 64
  let mk () : t = Array.create ~len:(piece_count * moves_per_piece) 0

  let index (T.Move data) piece =
    (T.piece_to_enum piece * moves_per_piece) + (data land (moves_per_piece - 1))
  ;;

  let get (table : t) move piece = table.(index move piece)

  let adjust (table : t) move piece change =
    let i = index move piece in
    table.(i) <- Score.blend table.(i) change
  ;;
end

module Continuation = struct
  type t = Bytes.t

  let bytes_per_score = 2

  let mk () : t =
    Bytes.make (piece_destinations * piece_destinations * bytes_per_score) '\000'
  ;;

  let row_of_slot slot = slot * piece_destinations
  let empty_row = row_of_slot Previous.empty_slot
  let offset row destination = (row + destination) * bytes_per_score

  let get (table : t) row destination =
    if row = empty_row then 0 else Bytes.get_int16_ne table (offset row destination)
  ;;

  let adjust (table : t) slot move piece change =
    if slot <> Previous.empty_slot
    then (
      let offset = offset (row_of_slot slot) (piece_destination move piece) in
      Bytes.set_int16_ne
        table
        offset
        (Score.blend (Bytes.get_int16_ne table offset) change))
  ;;
end

module By_capture = struct
  type t = int array

  let victim_count = piece_count + 1
  let mk () : t = Array.create ~len:(piece_destinations * victim_count) 0

  let index move piece victim =
    (piece_destination move piece * victim_count)
    + Option.value_map victim ~default:piece_count ~f:T.piece_to_enum
  ;;

  let get (table : t) move piece ~victim = table.(index move piece victim)

  let adjust (table : t) move piece ~victim change =
    let i = index move piece victim in
    table.(i) <- Score.blend table.(i) change
  ;;
end

type t =
  { by_move : By_move.t
  ; by_reply : Continuation.t
  ; by_follow_up : Continuation.t
  ; by_capture : By_capture.t
  ; correction : Correction.t
  }

type previous_move = Previous.t

let no_previous_move = Previous.none
let after_move = Previous.after_move
let after_null_move = Previous.after_null_move

let mk ?(correction = Correction.create ()) () =
  { by_move = By_move.mk ()
  ; by_reply = Continuation.mk ()
  ; by_follow_up = Continuation.mk ()
  ; by_capture = By_capture.mk ()
  ; correction
  }
;;

let correction t = t.correction

let[@inline] get t ~previous =
  let reply_row = Continuation.row_of_slot (Previous.last previous) in
  let follow_up_row = Continuation.row_of_slot (Previous.before_last previous) in
  fun move piece ->
    let destination = piece_destination move piece in
    By_move.get t.by_move move piece
    + (Continuation.get t.by_reply reply_row destination * 127 / 100)
    + (Continuation.get t.by_follow_up follow_up_row destination * 65 / 100)
;;

let adjust t ~previous move piece change =
  By_move.adjust t.by_move move piece change;
  Continuation.adjust t.by_reply (Previous.last previous) move piece change;
  Continuation.adjust t.by_follow_up (Previous.before_last previous) move piece change
;;

let update t ~previous move depth piece =
  adjust t ~previous move piece (Score.reward depth)
;;

let penalize t ~previous move depth piece =
  adjust t ~previous move piece (Score.penalty depth)
;;

let get_capture t move piece ~victim = By_capture.get t.by_capture move piece ~victim

let update_capture t move depth piece ~victim =
  By_capture.adjust t.by_capture move piece ~victim (Score.reward depth)
;;

let penalize_capture t move depth piece ~victim =
  By_capture.adjust t.by_capture move piece ~victim (Score.penalty depth)
;;
