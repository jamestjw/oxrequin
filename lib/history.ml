open Base
module T = Types.Types
module Bytes = Stdlib.Bytes

type t =
  { by_move : int array
  ; by_reply : Bytes.t
  }

type previous_move = int

let moves_per_piece = 64 * 64
let piece_count = List.length T.all_pieces
let piece_destinations = piece_count * 64
let bytes_per_score = 2

let mk () =
  { by_move = Array.create ~len:(piece_count * moves_per_piece) 0
  ; by_reply =
      Bytes.make (piece_destinations * piece_destinations * bytes_per_score) '\000'
  }
;;

let index (T.Move data) piece =
  (T.piece_to_enum piece * moves_per_piece) + (data land (moves_per_piece - 1))
;;

let piece_destination (T.Move data) piece = (T.piece_to_enum piece * 64) + (data land 63)
let no_previous_move = -1
let previous_move = piece_destination

let reply_offset previous move piece =
  ((previous * piece_destinations) + piece_destination move piece) * bytes_per_score
;;

let limit = 16000
let max_bonus = 4200
let bonus depth = Int.min max_bonus ((16 * depth * depth) + (128 * (depth - 1)))
let blend score bonus sign = score + (sign * bonus) - (score * bonus / limit)

let adjust table ~previous move depth piece sign =
  let bonus = bonus depth in
  let i = index move piece in
  table.by_move.(i) <- blend table.by_move.(i) bonus sign;
  if previous <> no_previous_move
  then (
    let offset = reply_offset previous move piece in
    let score = Bytes.get_int16_ne table.by_reply offset in
    Bytes.set_int16_ne table.by_reply offset (blend score bonus sign))
;;

let update table ~previous move depth piece = adjust table ~previous move depth piece 1

let penalize table ~previous move depth piece =
  adjust table ~previous move depth piece (-1)
;;

let get table ~previous move piece =
  let score = table.by_move.(index move piece) in
  if previous = no_previous_move
  then score
  else score + Bytes.get_int16_ne table.by_reply (reply_offset previous move piece)
;;
