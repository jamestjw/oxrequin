open Bigarray
module P = Position.Position
module T = Types.Types
module B = Bitboard.Bitboard

type buffer = (int, int16_signed_elt, c_layout) Array1.t

type output =
  { us : buffer
  ; them : buffer
  ; bias : int
  }

type t =
  { width : int
  ; scale : int
  ; weights : buffer
  ; outputs : output array
  ; fingerprint : string
  }

let max_accumulator_scale = 8192
let output_scale = 4096
let centipawn_scale = 200
let fingerprint network = network.fingerprint
let allocate n = Array1.create int16_signed c_layout n
let rows buckets = 769 + (2 * buckets)
let size width buckets = 28 + (2 * rows buckets * width) + (4 * buckets)
let ( let* ) = Result.bind
let read_int32_le bytes i = Int32.to_int (String.get_int32_le bytes i)

let decode_header bytes =
  let* buckets =
    if String.length bytes < 32
    then Error "truncated NNUE header"
    else (
      match String.sub bytes 0 8 with
      | "OXNNUE02" -> Ok 1
      | "OXNNUE03" -> Ok 8
      | "OXNNUE04" -> Ok 27
      | _ -> Error "unsupported NNUE version")
  in
  let read_field = read_int32_le bytes in
  let width = read_field 12
  and scale = read_field 16 in
  if
    read_field 8 <> 768
    || (not (List.mem width [ 128; 256; 512 ]))
    || (not (Utils.is_power_of_two scale))
    || scale > max_accumulator_scale
    || read_field 20 <> output_scale
    || read_field 24 <> centipawn_scale
    || String.length bytes <> size width buckets
  then Error "unsupported NNUE dimensions, scales or file size"
  else Ok (width, scale, buckets)
;;

let validate_accumulators weights width =
  let accumulator_bound neuron =
    let magnitude row = abs weights.{(row * width) + neuron} in
    let bias = magnitude 768 in
    List.init 768 magnitude
    |> List.sort (fun a b -> Int.compare b a)
    |> List.take 32
    |> List.fold_left ( + ) bias
  in
  if Seq.init width accumulator_bound |> Seq.exists (fun bound -> bound > 32767)
  then Error "unsafe NNUE accumulator range"
  else Ok ()
;;

let decode_outputs bytes weights width buckets =
  let biases_offset = 28 + (2 * Array1.dim weights) in
  Array.init buckets (fun i ->
    let row_offset = (769 + (2 * i)) * width in
    { us = Array1.sub weights row_offset width
    ; them = Array1.sub weights (row_offset + width) width
    ; bias = read_int32_le bytes (biases_offset + (4 * i))
    })
;;

let decode bytes =
  let* width, scale, buckets = decode_header bytes in
  let read_weight i = String.get_int16_le bytes (28 + (2 * i)) in
  let weights = Array1.init int16_signed c_layout (rows buckets * width) read_weight in
  let* () = validate_accumulators weights width in
  let outputs = decode_outputs bytes weights width buckets in
  let fingerprint = Digest.BLAKE256.to_hex (Digest.BLAKE256.string bytes) in
  Ok { width; scale; weights; outputs; fingerprint }
;;

let read_file eval_file =
  try
    In_channel.with_open_bin eval_file (fun file ->
      let length = In_channel.length file in
      if length > Int64.of_int (size 512 27)
      then Error "oversized network"
      else
        In_channel.really_input_string file (Int64.to_int length)
        |> Option.to_result ~none:"truncated network")
  with
  | Sys_error message -> Error message
;;

let load eval_file =
  let* bytes = read_file eval_file in
  decode bytes
;;

external copy : buffer -> int -> int -> unit = "ox_nnue_copy" [@@noalloc]

external edit_row : buffer -> int -> buffer -> int -> int -> unit = "ox_nnue_edit_row"
[@@noalloc]

external replace_row
  :  buffer
  -> (int[@untagged])
  -> buffer
  -> removed:(int[@untagged])
  -> added:(int[@untagged])
  -> (int[@untagged])
  -> unit
  = "ox_nnue_replace_row_bc" "ox_nnue_replace_row"
[@@noalloc]

external screlu_dot : buffer -> int -> buffer -> int -> int = "ox_nnue_screlu_dot"
[@@noalloc]

type stack =
  { network : t
  ; positions : P.t array
  ; acc : buffer
  ; mutable ready : int
  }

let feature pc sq = (T.piece_to_enum pc * 64) + T.square_to_enum sq

let piece_rows width pc sq =
  let white_row = feature pc sq * width in
  let black_row = feature (T.flip_piece_colour pc) (T.flip_sq_rank sq) * width in
  white_row, black_row
;;

let edit { network = { width; weights; _ }; acc; _ } pos base sign sq =
  match P.piece_on pos sq with
  | None -> ()
  | Some pc ->
    let white_row, black_row = piece_rows width pc sq in
    let signed_width = sign * width in
    edit_row acc base weights white_row signed_width;
    edit_row acc (base + width) weights black_row signed_width
;;

let replace_piece
      { network = { width; weights; _ }; acc; _ }
      base
      ~parent
      ~child
      ~src
      ~dst
  =
  let white_removed, black_removed = piece_rows width (P.piece_on_exn parent src) src in
  let white_added, black_added = piece_rows width (P.piece_on_exn child dst) dst in
  replace_row acc base weights ~removed:white_removed ~added:white_added width;
  replace_row acc (base + width) weights ~removed:black_removed ~added:black_added width
;;

let create network root =
  if B.popcount (P.pieces root) > 32 then invalid_arg "more than 32 pieces";
  let { width; weights; _ } = network in
  let acc = allocate ((T.max_ply + 1) * 2 * width) in
  let stack = { network; acc; positions = Array.make (T.max_ply + 1) root; ready = 0 } in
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
    stack.ready <- Int.min stack.ready (ply - 1))
;;

let changed_squares parent child =
  let diff f = B.bb_xor (f parent) (f child) in
  let colour c = diff (fun pos -> P.pieces_of_colour pos c) in
  (* A Chess960 king-rook swap can leave both color occupancies unchanged. *)
  let kings = diff (fun pos -> P.pieces_of_pt pos T.KING) in
  B.bb_or kings (B.bb_or (colour T.WHITE) (colour T.BLACK))
;;

let update stack ply =
  let parent = stack.positions.(ply - 1)
  and child = stack.positions.(ply) in
  let count = 2 * stack.network.width in
  let base = ply * count in
  let squares = changed_squares parent child in
  let rec apply pos sign squares =
    if B.bb_not_zero squares
    then (
      let bit, remaining = B.pop_lsb squares in
      edit stack pos base sign (B.bb_to_square bit);
      apply pos sign remaining)
  in
  let removed = B.bb_and squares (P.pieces parent) in
  let added = B.bb_and squares (P.pieces child) in
  if B.bb_is_empty removed || B.bb_is_empty added
  then (
    copy stack.acc base count;
    apply parent (-1) removed;
    apply child 1 added)
  else (
    let src, removed = B.pop_lsb removed in
    let dst, added = B.pop_lsb added in
    replace_piece
      stack
      base
      ~parent
      ~child
      ~src:(B.bb_to_square src)
      ~dst:(B.bb_to_square dst);
    apply parent (-1) removed;
    apply child 1 added)
;;

let to_cp scale total =
  let divisor = scale * scale * output_scale in
  let cp = ((abs total * centipawn_scale) + (divisor / 2)) / divisor in
  if total < 0 then -cp else cp
;;

let select_output network pos =
  let buckets = Array.length network.outputs in
  if buckets = 1
  then network.outputs.(0)
  else (
    let pieces = B.popcount (P.pieces pos) in
    network.outputs.(Int.max 0 ((pieces - 6) * buckets / 27)))
;;

let ensure_ready stack ply =
  for i = stack.ready + 1 to ply do
    update stack i
  done;
  stack.ready <- ply
;;

let score network pos acc ply =
  let { width; scale; _ } = network in
  let white_to_move = P.is_white_to_move pos in
  let output = select_output network pos in
  let base = ply * width * 2 in
  let us_offset = if white_to_move then base else base + width in
  let them_offset = if white_to_move then base + width else base in
  to_cp
    scale
    ((output.bias * scale)
     + screlu_dot acc us_offset output.us scale
     + screlu_dot acc them_offset output.them scale)
;;

let centipawns stack ply =
  ensure_ready stack ply;
  score stack.network stack.positions.(ply) stack.acc ply
;;

let to_internal_score ~white_to_move cp =
  let score =
    Int.min (T.value_tb_win_in_max_ply - 1) (((abs cp * T.pawn_value) + 50) / 100)
  in
  if white_to_move = (cp >= 0) then score else -score
;;

let evaluate stack ply =
  let white_to_move = P.is_white_to_move stack.positions.(ply) in
  to_internal_score ~white_to_move (centipawns stack ply)
;;

module For_testing = struct
  let decode = decode
  let changed_squares = changed_squares

  let refresh_neuron { width; weights; _ } pos ~white_perspective neuron =
    let weight row = weights.{(row * width) + neuron} in
    let add_piece sum sq =
      match P.piece_on pos sq with
      | None -> sum
      | Some pc ->
        let row =
          if white_perspective
          then feature pc sq
          else feature (T.flip_piece_colour pc) (T.flip_sq_rank sq)
        in
        sum + weight row
    in
    List.fold_left add_piece (weight 768) T.all_squares
  ;;

  let verify stack ply =
    let cp = centipawns stack ply in
    let { width; scale; _ } = stack.network in
    let pos = stack.positions.(ply) in
    let output = select_output stack.network pos in
    let contribution i =
      let white_perspective = i < width in
      let neuron = i mod width in
      let sum = refresh_neuron stack.network pos ~white_perspective neuron in
      if sum <> stack.acc.{(ply * 2 * width) + i} then failwith "NNUE sum mismatch";
      let a = Int.min scale (Int.max 0 sum) in
      let row =
        if P.is_white_to_move pos = white_perspective then output.us else output.them
      in
      a * a * row.{neuron}
    in
    let total =
      Seq.init (2 * width) contribution |> Seq.fold_left ( + ) (output.bias * scale)
    in
    if cp <> to_cp scale total then failwith "NNUE score mismatch"
  ;;
end
