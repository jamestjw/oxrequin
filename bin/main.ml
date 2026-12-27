open Requin

let () =
  let eval_file =
    match Array.to_list Sys.argv with
    | [ _; "--eval-file"; file ] -> Some file
    | _ :: "--eval-file" :: _ ->
      prerr_endline "Usage: oxrequin [--eval-file FILE]";
      exit 1
    | _ ->
      (match Sys.getenv_opt "OXREQUIN_EVAL_FILE" with
       | None | Some "" -> None
       | path -> path)
  in
  match eval_file with
  | None -> Uci.run ()
  | Some file ->
    (match Nnue.load file with
     | Ok network -> Uci.run ~eval_file:(file, network) ()
     | Error message ->
       Printf.eprintf "EvalFile error: %s\n%!" message;
       exit 1)
;;
