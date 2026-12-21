open Base
open Requin
module P = Position.Position
module T = Types.Types
module E = Evaluation

let position fen = P.from_fen fen |> Stdlib.Result.get_ok

let shelter fen colour =
  let pos = position fen in
  let front = E.king_shelter_mask pos colour in
  E.shelter_weakness pos colour front
;;

let%test_unit "shelter counts each file once and discounts advanced pawns" =
  let white fen = shelter fen T.WHITE in
  let intact = white "6k1/8/8/8/8/5P2/5PPP/6K1 w - - 0 1" in
  let advanced = white "6k1/8/8/8/8/5P2/6PP/6K1 w - - 0 1" in
  let exposed = white "6k1/8/8/8/8/8/6PP/6K1 w - - 0 1" in
  assert (intact = 0 && intact < advanced && advanced < exposed);
  assert (shelter "6k1/6pp/5p2/8/8/8/8/6K1 b - - 0 1" T.BLACK = advanced)
;;

let%test_unit "corner shelter does not wrap around the board" =
  assert (shelter "7k/6pp/8/8/8/8/8/K7 b - - 0 1" T.BLACK = 0);
  assert (shelter "7k/8/8/8/8/8/1P5P/K7 w - - 0 1" T.WHITE > 0)
;;

let%test_unit "a king on the far rank has no pawn shelter" =
  assert (shelter "6K1/8/8/8/8/8/8/6k1 w - - 0 1" T.WHITE > 0)
;;

let%test_unit "shelter penalty is smaller without an enemy queen" =
  let penalty fen = E.shelter_penalty (position fen) T.WHITE in
  let attack = penalty "6k1/8/8/q7/8/8/7P/6K1 w - - 0 1" in
  let quiet = penalty "6k1/8/8/8/8/8/7P/6K1 w - - 0 1" in
  assert (attack.mg > quiet.mg && attack.eg = 0 && quiet.eg = 0)
;;
