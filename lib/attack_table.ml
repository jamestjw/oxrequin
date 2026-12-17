type t = int64_u array

external make : int -> int64_u -> t = "%makearray_dynamic"
external load : t -> int -> int64_u = "%array_safe_get"
external store : t -> int -> int64_u -> unit = "%array_safe_set"

let create n = make n #0L
let get table index = U64.UInt64.box (load table index)
let set table index bits = store table index (U64.UInt64.unbox bits)
