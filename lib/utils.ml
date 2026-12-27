open Base

let words s =
  String.split_on_chars s ~on:[ ' '; '\t'; '\r'; '\n' ]
  |> List.filter ~f:(Fn.non String.is_empty)
;;

let is_power_of_two n = n > 0 && Int.is_pow2 n
let matrix_get matrix i j = Array.get (Array.get matrix i) j
let matrix_set matrix i j value = Array.set (Array.get matrix i) j value

(*
   * # 1--2;;
 * - : int list = [1; 2]
 * # 1--5;;
 * - : int list = [1; 2; 3; 4; 5]
 * # 5--10;;
 * - : int list = [5; 6; 7; 8; 9; 10]
*)
let ( -- ) i j =
  let rec aux n acc = if n < i then acc else aux (n - 1) (n :: acc) in
  aux j []
;;

let uncurry f (x, y) = f x y
let map_find m k ~default = Map.find m k |> Stdlib.Option.value ~default
