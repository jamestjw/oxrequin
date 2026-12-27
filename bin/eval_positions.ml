open Requin
module P = Position.Position

let () =
  let pawn_table = Pawns.create () in
  let evaluate =
    match Array.to_list Sys.argv with
    | [ _ ] ->
      fun pos ->
        let white_score = Evaluation.evaluate ~pawn_table pos in
        let score = if P.is_white_to_move pos then white_score else -white_score in
        float_of_int score *. 100. /. float_of_int Types.Types.pawn_value
    | [ _; "--eval-file"; eval_file ] ->
      let network =
        match Nnue.load eval_file with
        | Ok network -> network
        | Error message -> failwith message
      in
      fun pos -> float_of_int (Nnue.centipawns (Nnue.create network pos) 0)
    | _ -> failwith "Usage: eval_positions [--eval-file FILE]"
  in
  let rec loop line =
    match In_channel.input_line stdin with
    | None -> ()
    | Some fen ->
      (match P.from_fen fen with
       | Error message ->
         Printf.eprintf "FEN %d: %s\n%!" line message;
         exit 1
       | Ok pos ->
         Printf.printf "%.12g\n" (evaluate pos);
         loop (line + 1))
  in
  loop 1
;;
