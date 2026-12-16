open Base
open Requin
module TC = Time_control

let budget ?(white_to_move = true) ?(move_overhead_ms = 0) args =
  TC.budget (TC.parse_go args) ~white_to_move ~move_overhead_ms
  |> Option.map ~f:(fun { TC.soft_ms; hard_ms } -> soft_ms, hard_ms)
;;

let%test_unit "parse_go reads lichess-bot clock fields" =
  let go =
    TC.parse_go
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
  [%test_eq: int option] go.wtime (Some 60000);
  [%test_eq: int option] go.btime (Some 55000);
  [%test_eq: int] go.winc 2000;
  [%test_eq: int] go.binc 1000;
  [%test_eq: int option] go.movestogo (Some 20);
  [%test_eq: int option] go.movetime None
;;

let%test_unit "parse_go skips unknown tokens and defaults bad values" =
  let go =
    TC.parse_go [ "ponder"; "depth"; "4"; "wtime"; "abc"; "winc"; "x"; "movetime"; "250" ]
  in
  [%test_eq: int option] go.wtime None;
  [%test_eq: int option] go.btime None;
  [%test_eq: int] go.winc 0;
  [%test_eq: int] go.binc 0;
  [%test_eq: int option] go.movetime (Some 250);
  [%test_eq: int option] (TC.parse_go [ "wtime" ]).wtime None
;;

let%test_unit "sudden death spends a thirtieth of the clock" =
  [%test_eq: (int * int) option]
    (budget [ "wtime"; "60000"; "btime"; "1" ])
    (Some (2000, 8000))
;;

let%test_unit "increment adds three quarters of own increment" =
  [%test_eq: (int * int) option]
    (budget
       ~white_to_move:false
       [ "wtime"; "1"; "btime"; "60000"; "winc"; "9000"; "binc"; "2000" ])
    (Some (3500, 14000))
;;

let%test_unit "movestogo divides the clock and is clamped" =
  [%test_eq: (int * int) option]
    (budget [ "wtime"; "60000"; "movestogo"; "10" ])
    (Some (6000, 24000));
  [%test_eq: (int * int) option]
    (budget [ "wtime"; "60000"; "movestogo"; "0" ])
    (Some (30000, 30000));
  [%test_eq: (int * int) option]
    (budget [ "wtime"; "100000"; "movestogo"; "500" ])
    (Some (2000, 8000))
;;

let%test_unit "movetime wins and subtracts overhead" =
  [%test_eq: (int * int) option]
    (budget ~move_overhead_ms:30 [ "wtime"; "60000"; "movetime"; "200" ])
    (Some (170, 170))
;;

let%test_unit "overhead larger than the clock still allows a move" =
  [%test_eq: (int * int) option]
    (budget ~move_overhead_ms:30 [ "wtime"; "20"; "winc"; "1000" ])
    (Some (1, 1));
  [%test_eq: (int * int) option]
    (budget ~move_overhead_ms:500 [ "movetime"; "100" ])
    (Some (1, 1))
;;

let%test_unit "no clock means no budget" =
  [%test_eq: (int * int) option] (budget [ "depth"; "5" ]) None;
  [%test_eq: (int * int) option] (budget [ "btime"; "60000" ]) None
;;
