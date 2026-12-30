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

external probe_best_root_moves
  :  bitboards
  -> int
  -> bool
  -> int
  -> bool
  -> int array
  = "oxrequin_syzygy_best_root_moves"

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

let outside_tables pos =
  !largest = 0 || P.has_castling_rights pos || BB.popcount (P.pieces pos) > !largest
;;

let bitboards pos =
  { white = BB.to_int64 (P.pieces_of_colour pos T.WHITE)
  ; black = BB.to_int64 (P.pieces_of_colour pos T.BLACK)
  ; kings = BB.to_int64 (P.pieces_of_pt pos T.KING)
  ; queens = BB.to_int64 (P.pieces_of_pt pos T.QUEEN)
  ; rooks = BB.to_int64 (P.pieces_of_pt pos T.ROOK)
  ; bishops = BB.to_int64 (P.pieces_of_pt pos T.BISHOP)
  ; knights = BB.to_int64 (P.pieces_of_pt pos T.KNIGHT)
  ; pawns = BB.to_int64 (P.pieces_of_pt pos T.PAWN)
  }
;;

let ep_index pos = Option.value_map (P.ep_square pos) ~default:0 ~f:T.square_to_enum

let probe pos =
  if P.rule50_count pos <> 0 || outside_tables pos
  then None
  else (
    match probe_wdl (bitboards pos) (ep_index pos) (P.is_white_to_move pos) with
    | 0 -> Some Loss
    | 1 -> Some Draw
    | 2 -> Some Win
    | _ -> None)
;;

let fathom_move move =
  let promotion =
    match T.get_ppt move with
    | Some T.QUEEN -> 1
    | Some T.ROOK -> 2
    | Some T.BISHOP -> 3
    | Some T.KNIGHT -> 4
    | _ -> 0
  in
  (promotion lsl 12)
  lor (T.square_to_enum (T.move_src move) lsl 6)
  lor T.square_to_enum (T.move_dst move)
;;

let best_root_moves pos moves =
  if outside_tables pos
  then None
  else (
    match
      probe_best_root_moves
        (bitboards pos)
        (ep_index pos)
        (P.is_white_to_move pos)
        (P.rule50_count pos)
        (P.has_repeated pos)
    with
    | [||] -> None
    | best ->
      Some
        (List.filter moves ~f:(fun move ->
           Array.mem best (fathom_move move) ~equal:Int.equal)))
;;
