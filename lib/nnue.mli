type t
type stack

val load : string -> (t, string) result
val fingerprint : t -> string
val create : t -> Position.Position.t -> stack
val enter : stack -> int -> Position.Position.t -> unit
val centipawns : stack -> int -> int
val evaluate : stack -> int -> int

module For_testing : sig
  val decode : string -> (t, string) result
  val changed_squares : Position.Position.t -> Position.Position.t -> Bitboard.Bitboard.t
  val verify : stack -> int -> unit
end
