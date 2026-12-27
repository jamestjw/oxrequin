type t = int64_u array

external make : int -> int64_u -> t = "%makearray_dynamic"
external length : t -> int = "%array_length"
external unsafe_load : t -> int -> int64_u = "%array_unsafe_get"
external store : t -> int -> int64_u -> unit = "%array_safe_set"

let create n = make n #0L

(* The search spends a few percent of its instructions on bounds checks here, so
   only builds with assertions check. *)
let get table index =
  assert (index >= 0 && index < length table);
  U64.UInt64.box (unsafe_load table index)
;;

let set table index bits = store table index (U64.UInt64.unbox bits)

(* A matrix has 64 columns, one per square. *)
let create_matrix ~rows = create (rows * 64)
let matrix_get matrix row column = get matrix ((row * 64) + column)
let matrix_set matrix row column bits = set matrix ((row * 64) + column) bits
