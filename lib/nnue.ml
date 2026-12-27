open Bigarray
module P = Position.Position
module T = Types.Types
module B = Bitboard.Bitboard

type buffer = (int, int16_signed_elt, c_layout) Array1.t

type output =
  { us : buffer
  ; them : buffer
  ; offset : int
  }

type t =
  { width : int
  ; scale : int
  ; weights : buffer
  ; outputs : output array
  ; fingerprint : string
  }

let fingerprint net = net.fingerprint
let allocate n = Array1.create int16_signed c_layout n
let rows buckets = 769 + (2 * buckets)
let size width buckets = 28 + (2 * rows buckets * width) + (4 * buckets)

let decode bytes =
  let int32 i = Int32.to_int (String.get_int32_le bytes i) in
  if String.length bytes < 32 then invalid_arg "truncated NNUE header";
  let buckets =
    match String.sub bytes 0 8 with
    | "OXNNUE02" -> 1
    | "OXNNUE03" -> 8
    | "OXNNUE04" -> 27
    | _ -> invalid_arg "unsupported NNUE version"
  in
  let width = int32 12
  and scale = int32 16 in
  if
    int32 8 <> 768
    || (not (List.mem width [ 128; 256; 512 ]))
    || scale <= 0
    || scale > 8192
    || scale land (scale - 1) <> 0
    || int32 20 <> 4096
    || int32 24 <> 200
    || String.length bytes <> size width buckets
  then invalid_arg "unsupported NNUE dimensions, scales or file size";
  let read_weight i = String.get_int16_le bytes (28 + (2 * i)) in
  let weights = Array1.init int16_signed c_layout (rows buckets * width) read_weight in
  let accumulator_bound neuron =
    let magnitude row = abs weights.{(row * width) + neuron} in
    let bias = magnitude 768 in
    List.init 768 magnitude
    |> List.sort (fun a b -> Int.compare b a)
    |> List.take 32
    |> List.fold_left ( + ) bias
  in
  if Seq.init width accumulator_bound |> Seq.exists (fun bound -> bound > 32767)
  then invalid_arg "unsafe NNUE accumulator range";
  let outputs =
    Array.init buckets (fun i ->
      let start = (769 + (2 * i)) * width in
      { us = Array1.sub weights start width
      ; them = Array1.sub weights (start + width) width
      ; offset = int32 (28 + (2 * Array1.dim weights) + (4 * i))
      })
  in
  { width
  ; scale
  ; weights
  ; outputs
  ; fingerprint = Digest.BLAKE256.to_hex (Digest.BLAKE256.string bytes)
  }
;;

let load path =
  try
    In_channel.with_open_bin path (fun file ->
      let length = In_channel.length file in
      if length > Int64.of_int (size 512 27) then invalid_arg "oversized network";
      match In_channel.really_input_string file (Int64.to_int length) with
      | None -> Error "truncated network"
      | Some bytes -> Ok (decode bytes))
  with
  | Invalid_argument msg | Sys_error msg -> Error msg
;;

external copy : buffer -> int -> int -> unit = "ox_nnue_copy" [@@noalloc]

external edit_row : buffer -> int -> buffer -> int -> int -> unit = "ox_nnue_edit"
[@@noalloc]

external dot : buffer -> int -> buffer -> int -> int = "ox_nnue_dot" [@@noalloc]

type stack =
  { net : t
  ; positions : P.t array
  ; acc : buffer
  ; mutable ready : int
  }

let feature pc sq = (T.piece_to_enum pc * 64) + T.square_to_enum sq

let edit { net = { width; weights; _ }; acc; _ } pos base sign sq =
  match P.piece_on pos sq with
  | None -> ()
  | Some pc ->
    let white = feature pc sq in
    let black = feature (T.flip_piece_colour pc) (T.flip_sq_rank sq) in
    edit_row acc base weights (white * width) (sign * width);
    edit_row acc (base + width) weights (black * width) (sign * width)
;;

let create net root =
  if B.popcount (P.pieces root) > 32 then invalid_arg "more than 32 pieces";
  let { width; weights; _ } = net in
  let acc = allocate ((T.max_ply + 1) * 2 * width) in
  let stack = { net; acc; positions = Array.make (T.max_ply + 1) root; ready = 0 } in
  for i = 0 to width - 1 do
    let bias = weights.{(768 * width) + i} in
    acc.{i} <- bias;
    acc.{width + i} <- bias
  done;
  List.iter (edit stack root 0 1) T.all_squares;
  stack
;;

let enter stack ply pos =
  if ply <= 0 then invalid_arg "NNUE child ply";
  if stack.positions.(ply) != pos
  then (
    stack.positions.(ply) <- pos;
    stack.ready <- min stack.ready (ply - 1))
;;

let update stack ply =
  let p = stack.positions.(ply - 1)
  and q = stack.positions.(ply) in
  let count = 2 * stack.net.width in
  let base = ply * count in
  copy stack.acc base count;
  let diff f = B.bb_xor (f p) (f q) in
  let colour c = diff (fun board -> P.pieces_of_colour board c) in
  (* A Chess960 king-rook swap can leave both color occupancies unchanged. *)
  let kings = diff (fun board -> P.pieces_of_pt board T.KING) in
  let mask = B.bb_or kings (B.bb_or (colour T.WHITE) (colour T.BLACK)) in
  let rec apply board sign bits =
    if B.bb_not_zero bits
    then (
      let bit, rest = B.pop_lsb bits in
      edit stack board base sign (B.bb_to_square bit);
      apply board sign rest)
  in
  apply p (-1) mask;
  apply q 1 mask
;;

let to_cp scale total =
  let divisor = scale * scale * 4096 in
  let cp = ((abs total * 200) + (divisor / 2)) / divisor in
  if total < 0 then -cp else cp
;;

let output net pos =
  let buckets = Array.length net.outputs in
  if buckets = 1
  then net.outputs.(0)
  else (
    let pieces = B.popcount (P.pieces pos) in
    net.outputs.(max 0 ((pieces - 6) * buckets / 27)))
;;

let centipawns stack ply =
  let { width; scale; _ } = stack.net in
  let pos = stack.positions.(ply) in
  let white = P.is_white_to_move pos in
  let head = output stack.net pos in
  for i = stack.ready + 1 to ply do
    update stack i
  done;
  stack.ready <- ply;
  let base = ply * width * 2 in
  let us = if white then base else base + width in
  let them = if white then base + width else base in
  to_cp
    scale
    ((head.offset * scale)
     + dot stack.acc us head.us scale
     + dot stack.acc them head.them scale)
;;

let evaluate stack ply =
  let cp = centipawns stack ply in
  let score =
    min (T.value_tb_win_in_max_ply - 1) (((abs cp * T.pawn_value) + 50) / 100)
  in
  if P.is_white_to_move stack.positions.(ply) = (cp >= 0) then score else -score
;;

module For_testing = struct
  let verify stack ply =
    let cp = centipawns stack ply in
    let { width; weights; scale; _ } = stack.net in
    let pos = stack.positions.(ply) in
    let head = output stack.net pos in
    let total = ref (head.offset * scale) in
    for i = 0 to (2 * width) - 1 do
      let j = i mod width in
      let sum = ref weights.{(768 * width) + j} in
      List.iter
        (fun sq ->
           match P.piece_on pos sq with
           | None -> ()
           | Some pc ->
             let row =
               if i < width
               then feature pc sq
               else feature (T.flip_piece_colour pc) (T.flip_sq_rank sq)
             in
             sum := !sum + weights.{(row * width) + j})
        T.all_squares;
      if !sum <> stack.acc.{(ply * 2 * width) + i} then failwith "NNUE sum mismatch";
      let a = min scale (max 0 !sum) in
      let row = if P.is_white_to_move pos = (i < width) then head.us else head.them in
      total := !total + (a * a * row.{j})
    done;
    if cp <> to_cp scale !total then failwith "NNUE score mismatch"
  ;;
end
