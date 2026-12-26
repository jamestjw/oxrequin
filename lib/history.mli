open Types

type t
type previous_move [@@immediate]

val no_previous_move : previous_move
val previous_move : Types.move -> Types.piece -> previous_move
val mk : unit -> t
val get : t -> previous:previous_move -> Types.move -> Types.piece -> int
val update : t -> previous:previous_move -> Types.move -> int -> Types.piece -> unit
val penalize : t -> previous:previous_move -> Types.move -> int -> Types.piece -> unit
