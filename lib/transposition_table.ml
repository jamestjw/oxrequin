open Base
open Types
module UInt64 = U64.UInt64
module Mutex = Stdlib.Mutex
module Atomic = Stdlib.Atomic

(* Inspired by https://github.com/kobolabs/stockfish/blob/master/tt.h *)

let cluster_size = 4
let num_entries = 1572864
let num_clusters = num_entries / cluster_size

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

(* An entry takes 16 bytes: the key, then one packed word. A word of zero marks
   an empty slot, because a stored entry always has a bound.
     bits  0-15: move
     bits 16-31: value + 32768
     bits 32-47: static eval + 32768
     bits 48-55: depth
     bits 56-57: bound
     bits 58-62: generation, modulo 32 *)
let entry_bytes = 16
let cluster_bytes = cluster_size * entry_bytes
let value_offset = 32768
let generation_mask = 31

type t =
  { data : Bytes.t
  ; generation : int Atomic.t
  ; mutable locks : Mutex.t array
  }

let mk () =
  { data = Bytes.make (num_clusters * cluster_bytes) '\000'
  ; generation = Atomic.make 0
  ; locks = [||]
  }
;;

let set_shared tt shared =
  if not shared
  then tt.locks <- [||]
  else if Array.is_empty tt.locks
  then tt.locks <- Array.init 256 ~f:(fun _ -> Mutex.create ())
;;

let clear { data; _ } = Bytes.fill data ~pos:0 ~len:(Bytes.length data) '\000'

let cluster_pos key =
  (* Only take the lower 32 bits. We must use modulo here because the cluster
     count is not a power of two. *)
  let key32 = UInt64.logand key (UInt64.of_int 0xFFFFFFFF) |> UInt64.to_int in
  Int.rem key32 num_clusters * cluster_bytes
;;

let key_at data pos = Stdlib.Bytes.get_int64_ne data pos
let word_at data pos = Int64.to_int_trunc (Stdlib.Bytes.get_int64_ne data (pos + 8))
let move_of_word word = Types.Move (word land 0xFFFF)
let depth_of_word word = (word lsr 48) land 0xFF
let generation_of_word word = (word lsr 58) land generation_mask

let bound_of_word word =
  match (word lsr 56) land 3 with
  | 0 -> BOUND_NONE
  | 1 -> BOUND_UPPER
  | 2 -> BOUND_LOWER
  | _ -> BOUND_EXACT
;;

let bound_to_int = function
  | BOUND_NONE -> 0
  | BOUND_UPPER -> 1
  | BOUND_LOWER -> 2
  | BOUND_EXACT -> 3
;;

let entry_of_word word =
  { depth = depth_of_word word
  ; bound = bound_of_word word
  ; move = move_of_word word
  ; value = ((word lsr 16) land 0xFFFF) - value_offset
  ; eval_value = ((word lsr 32) land 0xFFFF) - value_offset
  }
;;

let with_cluster tt key f =
  let cluster = cluster_pos key in
  let n = Array.length tt.locks in
  if n = 0
  then f cluster
  else (
    let stripe = cluster / cluster_bytes land (n - 1) in
    Mutex.protect tt.locks.(stripe) (fun () -> f cluster))
;;

let probe_cluster data key cluster =
  let rec find i =
    if i = cluster_size
    then None
    else (
      let pos = cluster + (i * entry_bytes) in
      let word = word_at data pos in
      if word = 0
      then None
      else if UInt64.equal key (key_at data pos)
      then Some (entry_of_word word)
      else find (i + 1))
  in
  find 0
;;

let probe tt key = with_cluster tt key (fun cluster -> probe_cluster tt.data key cluster)

let store_cluster { data; generation; _ } ~key ~m ~depth ~bound ~value ~eval_value cluster
  =
  assert (depth >= 0 && depth <= 0xFF && not (equal_bound bound BOUND_NONE));
  let generation = Atomic.get generation land generation_mask in
  let rec find_set_pos i best =
    if i = cluster_size
    then m, best
    else (
      let pos = cluster + (i * entry_bytes) in
      let word = word_at data pos in
      (* Entry is either empty, or we found an old entry that we should
         update *)
      if word = 0 || UInt64.equal key (key_at data pos)
      then
        (* If the new move is none, then we preserve the old move *)
        (if Types.move_is_none m then move_of_word word else m), pos
      else (
        (* Implement replace strategy *)
        let replace = word_at data best in
        (* If the previous candidate is from an older generation, then it is
           better than this one *)
        let c1 = if generation_of_word replace = generation then 2 else 0 in
        (* If this entry is from the current generation, then we don't really
           want to replace it. If it has an exact bound, then it is also more
           likely to be valuable and hence undesirable to replace. *)
        let c2 =
          if
            generation_of_word word = generation
            || equal_bound (bound_of_word word) BOUND_EXACT
          then -2
          else 0
        in
        (* If the current entry has been searched to a lower depth, then we
           should replace it. *)
        let c3 = if depth_of_word word < depth_of_word replace then 1 else 0 in
        find_set_pos (i + 1) (if c1 + c2 + c3 > 0 then pos else best)))
  in
  let Move move, pos = find_set_pos 0 cluster in
  let word =
    move
    lor ((value + value_offset) lsl 16)
    lor ((eval_value + value_offset) lsl 32)
    lor (depth lsl 48)
    lor (bound_to_int bound lsl 56)
    lor (generation lsl 58)
  in
  Stdlib.Bytes.set_int64_ne data pos key;
  Stdlib.Bytes.set_int64_ne data (pos + 8) (Int64.of_int word)
;;

let store tt ~key ~m ~depth ~bound ~value ~eval_value =
  with_cluster tt key (fun cluster ->
    store_cluster tt ~key ~m ~depth ~bound ~value ~eval_value cluster)
;;

(*
   * `new_search` is called at the beginning of every new search.
 * It increments the `generation` variable, which is used to
 * distinguish transposition table entries from previous searches
 * from entries from the current search.
*)
let new_search tt = Atomic.incr tt.generation
