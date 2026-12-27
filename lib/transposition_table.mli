open Types

type t

type bound =
  | BOUND_NONE
  | BOUND_UPPER
  | BOUND_LOWER
  | BOUND_EXACT
[@@deriving eq]

type entry =
  { depth : int
  ; bound : bound
  ; move : Types.move
  ; value : Types.value
  ; eval_value : Types.value
  }

val default_megabytes : int
val max_megabytes : int
val mk : ?megabytes:int -> unit -> t
val clear : t -> unit
val new_search : t -> unit

(** Starts loading the entries for a key that will be probed soon. *)
val prefetch : t -> U64.UInt64.t -> unit

val probe : t -> U64.UInt64.t -> entry option

val store
  :  t
  -> key:U64.UInt64.t
  -> m:Types.move
  -> depth:int
  -> bound:bound
  -> value:Types.value
  -> eval_value:Types.value
  -> unit
