open Base
module P = Position.Position
module T = Types.Types
module TT = Transposition_table
module Bytes = Stdlib.Bytes

(*
   How far search scores were from the network's scores in similar positions.
   A position reads one entry from each of three tables:

   pieces that choose the entry         table   weight
   pawns of both sides  ------------->  pawns     2  --+
   White's king and other pieces  --->  white     1  --+-->  average = expected_error
   Black's king and other pieces  --->  black     1  --+

   [apply] adds the expected error to the network's score. It adds less and less
   as that score goes from 5 to 10 pawns, and nothing beyond that.

   All three tables have this layout. The low 14 bits of a hash of the pieces
   choose the bucket, and the side to move chooses the entry in it:

   bucket           0               1                        16383
   to move     White   Black   White   Black             White   Black
             +-------+-------+-------+-------+-- ... --+-------+-------+
             |  i16  |  i16  |  i16  |  i16  |         |  i16  |  i16  |
             +-------+-------+-------+-------+-- ... --+-------+-------+
   byte      0       2       4       6       8         65532   65534   65536

   An entry is a signed error, search score - network score, in 1/32 of a score
   unit. It never exceeds one pawn. Different sets of pieces can share a bucket.
*)
type t =
  { pawns : Bytes.t
  ; white : Bytes.t
  ; black : Bytes.t
  }

let buckets = 16384
let scale = 32
let limit = scale * T.pawn_value
let span = 5 * T.pawn_value
let trust raw = Int.clamp_exn ((2 * span) - Int.abs raw) ~min:0 ~max:span

let create () =
  let table () = Bytes.make (2 * 2 * buckets) '\000' in
  { pawns = table (); white = table (); black = table () }
;;

let offset pos key =
  (4 * (key land (buckets - 1))) + (2 * T.colour_to_enum (P.side_to_move pos))
;;

let pawn_offset pos = offset pos (U64.UInt64.to_int (P.pawn_key pos))
let white_offset pos = offset pos (P.non_pawn_key pos T.WHITE)
let black_offset pos = offset pos (P.non_pawn_key pos T.BLACK)

let expected_error t pos =
  let pawns = Bytes.get_int16_ne t.pawns (pawn_offset pos) in
  let white = Bytes.get_int16_ne t.white (white_offset pos) in
  let black = Bytes.get_int16_ne t.black (black_offset pos) in
  ((2 * pawns) + white + black) / 4
;;

let apply table pos raw =
  match table with
  | None -> raw
  | Some t -> raw + (expected_error t pos * trust raw / (scale * span))
;;

let update t pos ~depth ~raw ~score ~bound =
  let error = ((score - raw) * scale) - expected_error t pos in
  let informative =
    match bound with
    | TT.BOUND_LOWER -> error > 0
    | TT.BOUND_UPPER -> error < 0
    | TT.BOUND_EXACT -> true
    | TT.BOUND_NONE -> false
  in
  if informative && trust raw > 0 && Int.abs score < T.value_tb_win_in_max_ply
  then (
    let clamp value limit = Int.clamp_exn value ~min:(-limit) ~max:limit in
    let change = clamp error (2 * limit) * Int.min 16 (depth + 1) / 64 in
    let adjust table i =
      Bytes.set_int16_ne table i (clamp (Bytes.get_int16_ne table i + change) limit)
    in
    adjust t.pawns (pawn_offset pos);
    adjust t.white (white_offset pos);
    adjust t.black (black_offset pos))
;;

let%test_unit "only informative bounds adjust the evaluation for this turn" =
  let t = create () in
  let pos = P.from_start_pos in
  let learn bound score = update t pos ~depth:7 ~raw:0 ~score ~bound in
  let read pos = apply (Some t) pos 0 in
  learn TT.BOUND_LOWER (-100);
  learn TT.BOUND_UPPER 100;
  learn TT.BOUND_EXACT T.value_tb;
  assert (read pos = 0);
  learn TT.BOUND_LOWER 128;
  assert (read pos = 16);
  assert (read (P.do_null_move pos) = 0);
  let after dst src = P.do_null_move (P.do_move' pos (T.mk_move dst src)) in
  assert (read (after T.E4 T.E2) = 8);
  assert (read (after T.F3 T.G1) = 12);
  let knights = P.do_move' (P.do_move' pos (T.mk_move T.F3 T.G1)) (T.mk_move T.F6 T.G8) in
  assert (read knights = 8);
  learn TT.BOUND_UPPER (-128);
  assert (read pos < 0);
  for _ = 1 to 20 do
    learn TT.BOUND_EXACT 1000
  done;
  assert (read pos = T.pawn_value);
  List.iter [ -1; 1 ] ~f:(fun sign ->
    let raw = sign * 10 * T.pawn_value in
    assert (apply (Some t) pos raw = raw);
    update t pos ~depth:7 ~raw ~score:(raw - 100) ~bound:TT.BOUND_EXACT;
    assert (read pos = T.pawn_value))
;;
