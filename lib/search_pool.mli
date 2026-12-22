type t

val single : t
val create : int -> t
val size : t -> int
val run : t -> helper:(int -> unit) -> main:(unit -> 'a) -> 'a
val close : t -> unit
