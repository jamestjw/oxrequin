open Requin

let () =
  match Array.to_list Sys.argv with
  | [ _; "--eval-file"; file ] ->
    (match Nnue.load file with
     | Ok network -> Uci.run ~network ()
     | Error message ->
       Printf.eprintf "EvalFile error: %s\n%!" message;
       exit 1)
  | _ :: "--eval-file" :: _ ->
    prerr_endline "Usage: oxrequin [--eval-file FILE]";
    exit 1
  | _ -> Uci.run ()
;;
