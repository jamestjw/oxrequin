open Base
module P = Position.Position
module T = Types.Types
module BB = Bitboard.Bitboard

type path_status =
  | Disabled
  | Unavailable
  | No_tables
  | Ready of int

type wdl =
  | Loss
  | Draw
  | Win

(* The C stub reads these fields by index in declaration order. *)
type bitboards =
  { white : int64
  ; black : int64
  ; kings : int64
  ; queens : int64
  ; rooks : int64
  ; bishops : int64
  ; knights : int64
  ; pawns : int64
  }
[@@warning "-69"]

external init : string -> int = "oxrequin_syzygy_init"
external probe_wdl : bitboards -> int -> bool -> int = "oxrequin_syzygy_probe_wdl"

let largest = ref 0

let set_path path =
  let disabled = String.is_empty path || String.equal path "<empty>" in
  let path =
    if disabled
    then ""
    else (
      let separator = if Stdlib.Sys.win32 then ';' else ':' in
      String.split path ~on:separator
      |> List.filter ~f:(fun directory ->
        not (String.is_empty directory || String.contains directory '\x00'))
      |> String.concat ~sep:(String.of_char separator))
  in
  let result = init path in
  largest := Int.max result 0;
  if disabled
  then Disabled
  else if result < 0
  then Unavailable
  else if result = 0
  then No_tables
  else Ready result
;;

let probe pos =
  if
    !largest = 0
    || P.rule50_count pos <> 0
    || P.has_castling_rights pos
    || BB.popcount (P.pieces pos) > !largest
  then None
  else (
    let boards =
      { white = BB.to_int64 (P.pieces_of_colour pos T.WHITE)
      ; black = BB.to_int64 (P.pieces_of_colour pos T.BLACK)
      ; kings = BB.to_int64 (P.pieces_of_pt pos T.KING)
      ; queens = BB.to_int64 (P.pieces_of_pt pos T.QUEEN)
      ; rooks = BB.to_int64 (P.pieces_of_pt pos T.ROOK)
      ; bishops = BB.to_int64 (P.pieces_of_pt pos T.BISHOP)
      ; knights = BB.to_int64 (P.pieces_of_pt pos T.KNIGHT)
      ; pawns = BB.to_int64 (P.pieces_of_pt pos T.PAWN)
      }
    in
    let ep = Option.value_map (P.ep_square pos) ~default:0 ~f:T.square_to_enum in
    match probe_wdl boards ep (P.is_white_to_move pos) with
    | 0 -> Some Loss
    | 1 -> Some Draw
    | 2 -> Some Win
    | _ -> None)
;;
