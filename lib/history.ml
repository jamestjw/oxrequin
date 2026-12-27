open Base
module T = Types.Types

type t = int array

let moves_per_piece = 64 * 64
let mk () = Array.create ~len:(List.length T.all_pieces * moves_per_piece) 0

let index (T.Move data) piece =
  (T.piece_to_enum piece * moves_per_piece) + (data land (moves_per_piece - 1))
;;

let limit = 16000
let max_bonus = 4200
let bonus depth = Int.min max_bonus ((16 * depth * depth) + (128 * (depth - 1)))

let adjust table move depth piece sign =
  let i = index move piece in
  let score = table.(i) in
  let bonus = bonus depth in
  table.(i) <- score + (sign * bonus) - (score * bonus / limit)
;;

let update table move depth piece = adjust table move depth piece 1
let penalize table move depth piece = adjust table move depth piece (-1)
let get table move piece = table.(index move piece)
