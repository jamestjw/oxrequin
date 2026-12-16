open Base
open Requin

let%test_unit "format_uci_score converts internal scores to centipawns" =
  [%test_eq: string] (Uci.format_uci_score 208) "score cp 100";
  [%test_eq: string] (Uci.format_uci_score (-208)) "score cp -100"
;;

let%test_unit "format_uci_score leaves mate scores unscaled" =
  [%test_eq: string] (Uci.format_uci_score 31998) "score mate 1";
  [%test_eq: string] (Uci.format_uci_score (-31998)) "score mate -1"
;;

let%test_unit "parse_go reads lichess-bot clock fields" =
  let { Uci.clock; depth } =
    Uci.parse_go
      [ "wtime"
      ; "60000"
      ; "btime"
      ; "55000"
      ; "winc"
      ; "2000"
      ; "binc"
      ; "1000"
      ; "movestogo"
      ; "20"
      ]
  in
  [%test_eq: int option] clock.wtime (Some 60000);
  [%test_eq: int option] clock.btime (Some 55000);
  [%test_eq: int] clock.winc 2000;
  [%test_eq: int] clock.binc 1000;
  [%test_eq: int option] clock.movestogo (Some 20);
  [%test_eq: int option] clock.movetime None;
  [%test_eq: int option] depth None
;;

let%test_unit "parse_go skips unknown tokens and defaults bad values" =
  let { Uci.clock; depth } =
    Uci.parse_go
      [ "ponder"; "depth"; "4"; "wtime"; "abc"; "winc"; "x"; "movetime"; "250" ]
  in
  [%test_eq: int option] clock.wtime None;
  [%test_eq: int option] clock.btime None;
  [%test_eq: int] clock.winc 0;
  [%test_eq: int] clock.binc 0;
  [%test_eq: int option] clock.movetime (Some 250);
  [%test_eq: int option] depth (Some 4);
  [%test_eq: int option] (Uci.parse_go [ "wtime" ]).clock.wtime None
;;

let%test_unit "parse_go accepts only a depth within the search's ply limit" =
  let depth args = (Uci.parse_go args).depth in
  [%test_eq: int option] (depth [ "depth"; "3" ]) (Some 3);
  [%test_eq: int option] (depth [ "wtime"; "5000"; "depth"; "4" ]) (Some 4);
  [%test_eq: int option] (depth [ "depth"; "128" ]) (Some 128);
  [%test_eq: int option] (depth [ "depth"; "0" ]) None;
  [%test_eq: int option] (depth [ "depth"; "129" ]) None;
  [%test_eq: int option] (depth [ "depth"; "five" ]) None;
  [%test_eq: int option] (depth [ "wtime"; "5000" ]) None;
  [%test_eq: int option] (depth []) None
;;
