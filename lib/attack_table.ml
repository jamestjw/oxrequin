type t = int64_u array

external make : int -> int64_u -> t = "%makearray_dynamic"
external box : int64_u -> int64 = "%box_int64"
external unbox : int64 -> int64_u = "%unbox_int64"
external load : t -> int -> int64_u = "%array_safe_get"
external store : t -> int -> int64_u -> unit = "%array_safe_set"

let create n = make n #0L
let get table index = box (load table index)
let set table index bits = store table index (unbox bits)
