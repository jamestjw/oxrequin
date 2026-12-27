open Requin

let () =
  let eval_file =
    match Array.to_list Sys.argv with
    | [ _; "--eval-file"; eval_file ] -> Some eval_file
    | _ :: "--eval-file" :: _ ->
      prerr_endline "Usage: oxrequin [--eval-file FILE]";
      exit 1
    | _ ->
      (match Sys.getenv_opt "OXREQUIN_EVAL_FILE" with
       | None | Some "" -> None
       | eval_file -> eval_file)
  in
  match eval_file with
  | None -> Uci.run ()
  | Some eval_file ->
    (match Nnue.load eval_file with
     | Ok network -> Uci.run ~startup_network:(eval_file, network) ()
     | Error message ->
       Printf.eprintf "EvalFile error: %s\n%!" message;
       exit 1)
;;
