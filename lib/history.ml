open Base
module T = Types.Types

type t = int array

let moves_per_piece = 64 * 64
let mk () = Array.create ~len:(List.length T.all_pieces * moves_per_piece) 0

let index (move : T.move) piece =
  (T.piece_to_enum piece * moves_per_piece) + (move.data land (moves_per_piece - 1))
;;

let limit = 16000

let adjust table move depth piece sign =
  let i = index move piece in
  let score = table.(i) in
  let bonus = Int.min limit (depth * depth) in
  table.(i) <- score + (sign * bonus) - (score * bonus / limit)
;;

let update table move depth piece = adjust table move depth piece 1
let penalize table move depth piece = adjust table move depth piece (-1)
let get table move piece = table.(index move piece)
let decay table = Array.map_inplace table ~f:(fun score -> score / 2)
