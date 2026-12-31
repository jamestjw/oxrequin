open Types

type t
type previous_move [@@immediate]

val no_previous_move : previous_move
val after_move : previous_move -> Types.move -> Types.piece -> previous_move
val after_null_move : previous_move -> previous_move
val mk : ?correction:Correction.t -> unit -> t
val correction : t -> Correction.t
val get : t -> previous:previous_move -> Types.move -> Types.piece -> int
val update : t -> previous:previous_move -> Types.move -> int -> Types.piece -> unit
val penalize : t -> previous:previous_move -> Types.move -> int -> Types.piece -> unit
val get_capture : t -> Types.move -> Types.piece -> victim:Types.piece option -> int

val update_capture
  :  t
  -> Types.move
  -> int
  -> Types.piece
  -> victim:Types.piece option
  -> unit

val penalize_capture
  :  t
  -> Types.move
  -> int
  -> Types.piece
  -> victim:Types.piece option
  -> unit
