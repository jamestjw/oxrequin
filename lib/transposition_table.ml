open Base
open Types
module UInt64 = U64.UInt64
module Atomic = Stdlib.Atomic

(* Inspired by https://github.com/kobolabs/stockfish/blob/master/tt.h *)

let cluster_size = 4
let default_megabytes = 24
let max_megabytes = 32768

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

(* Hyatt's XOR verification: store (key XOR word, word) without locking.
   A reader that sees parts of two writes, even within one word, will normally
   reconstruct a different key and miss. Zero marks an empty payload because a
   stored entry always has a bound.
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
  ; clusters : int
  ; generation : int Atomic.t
  }

let mk ?(megabytes = default_megabytes) () =
  let clusters = megabytes * 1024 * 1024 / cluster_bytes in
  { data = Bytes.make (clusters * cluster_bytes) '\000'
  ; clusters
  ; generation = Atomic.make 0
  }
;;

let load64 data pos = Bytes.unsafe_get_int64 data pos
let store64 data pos word = Bytes.unsafe_set_int64 data pos word

let clear { data; _ } = Bytes.fill data ~pos:0 ~len:(Bytes.length data) '\000'

let cluster_pos clusters key =
  let key32 = UInt64.logand key (UInt64.of_int 0xFFFFFFFF) |> UInt64.to_int in
  ((key32 * clusters) lsr 32) * cluster_bytes
;;

external prefetch_bytes
  :  Bytes.t
  -> (int[@untagged])
  -> unit
  = "ox_tt_prefetch_bc" "ox_tt_prefetch"
[@@noalloc]

let prefetch { data; clusters; _ } key = prefetch_bytes data (cluster_pos clusters key)
let word_at data pos = Int64.to_int_trunc (load64 data (pos + 8))
let verification_key key word = UInt64.logxor key (Int64.of_int word)
let matches data pos key word = UInt64.equal (load64 data pos) (verification_key key word)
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

let probe { data; clusters; _ } key =
  let cluster = cluster_pos clusters key in
  let rec find i =
    if i = cluster_size
    then None
    else (
      let pos = cluster + (i * entry_bytes) in
      let word = word_at data pos in
      if word = 0
      then None
      else if matches data pos key word
      then Some (entry_of_word word)
      else find (i + 1))
  in
  find 0
;;

let store { data; clusters; generation } ~key ~m ~depth ~bound ~value ~eval_value =
  assert (depth >= 0 && depth <= 0xFF && not (equal_bound bound BOUND_NONE));
  let cluster = cluster_pos clusters key in
  let generation = Atomic.get generation land generation_mask in
  let rec find_set_pos i best =
    if i = cluster_size
    then m, best
    else (
      let pos = cluster + (i * entry_bytes) in
      let word = word_at data pos in
      (* Entry is either empty, or we found an old entry that we should
         update *)
      if word = 0 || matches data pos key word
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
  store64 data pos (verification_key key word);
  store64 data (pos + 8) (Int64.of_int word)
;;

(*
   * `new_search` is called at the beginning of every new search.
 * It increments the `generation` variable, which is used to
 * distinguish transposition table entries from previous searches
 * from entries from the current search.
*)
let new_search tt = Atomic.incr tt.generation

let%test_unit "both orders of mixed TT writes miss" =
  let tt = mk () in
  let put key value =
    store tt ~key ~m:Types.none_move ~depth:3 ~bound:BOUND_EXACT ~value ~eval_value:0
  in
  let a = 0L in
  let b = 0x8000000000000000L in
  put a 17;
  let check_a = load64 tt.data 0 in
  let word_a = load64 tt.data 8 in
  clear tt;
  put b 42;
  let check_b = load64 tt.data 0 in
  let miss () =
    assert (Option.is_none (probe tt a));
    assert (Option.is_none (probe tt b))
  in
  store64 tt.data 0 check_a;
  miss ();
  store64 tt.data 8 word_a;
  [%test_eq: int] (Option.value_exn (probe tt a)).value 17;
  store64 tt.data 0 check_b;
  miss ()
;;
