open Requin
module P = Position.Position

let () =
  let pawn_table = Pawns.create () in
  let rec loop line =
    match In_channel.input_line stdin with
    | None -> ()
    | Some fen ->
      (match P.from_fen fen with
       | Error message ->
         Printf.eprintf "FEN %d: %s\n%!" line message;
         exit 1
       | Ok pos ->
         let white = Evaluation.evaluate ~pawn_table pos in
         let score = if P.is_white_to_move pos then white else -white in
         Printf.printf
           "%.12g\n"
           (float_of_int score *. 100. /. float_of_int Types.Types.pawn_value);
         loop (line + 1))
  in
  loop 1
;;
