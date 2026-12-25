open Base
open Requin
module TC = Time_control

let budget
      ?(white_to_move = true)
      ?(move_overhead_ms = 0)
      ?wtime
      ?btime
      ?(winc = 0)
      ?(binc = 0)
      ?movestogo
      ?movetime
      ()
  =
  TC.budget
    { wtime; btime; winc; binc; movestogo; movetime }
    ~white_to_move
    ~move_overhead_ms
  |> Option.map ~f:(fun { TC.soft_ms; hard_ms } -> soft_ms, hard_ms)
;;

let%test_unit "sudden death spends a twentieth of the clock" =
  [%test_eq: (int * int) option] (budget ~wtime:60000 ~btime:1 ()) (Some (3000, 12000))
;;

let%test_unit "increment adds three quarters of own increment" =
  [%test_eq: (int * int) option]
    (budget ~white_to_move:false ~wtime:1 ~btime:60000 ~winc:9000 ~binc:2000 ())
    (Some (4500, 18000))
;;

let%test_unit "movestogo divides the clock and is clamped" =
  [%test_eq: (int * int) option]
    (budget ~wtime:60000 ~movestogo:10 ())
    (Some (6000, 24000));
  [%test_eq: (int * int) option]
    (budget ~wtime:60000 ~movestogo:0 ())
    (Some (30000, 30000));
  [%test_eq: (int * int) option]
    (budget ~wtime:100000 ~movestogo:500 ())
    (Some (2000, 8000))
;;

let%test_unit "movetime wins and subtracts overhead" =
  [%test_eq: (int * int) option]
    (budget ~move_overhead_ms:30 ~wtime:60000 ~movetime:200 ())
    (Some (170, 170))
;;

let%test_unit "overhead larger than the clock still allows a move" =
  [%test_eq: (int * int) option]
    (budget ~move_overhead_ms:30 ~wtime:20 ~winc:1000 ())
    (Some (1, 1));
  [%test_eq: (int * int) option]
    (budget ~move_overhead_ms:500 ~movetime:100 ())
    (Some (1, 1))
;;

let%test_unit "no clock means no budget" =
  [%test_eq: (int * int) option] (budget ()) None;
  [%test_eq: (int * int) option] (budget ~btime:60000 ()) None
;;

let%test_unit "soft limit shrinks for settled moves and grows for falling scores" =
  let factor ?(stability = 5) ?(score_drop = 0) ?(best_effort = 0.6) () =
    TC.soft_scale ~stability ~score_drop ~best_effort
  in
  let base = factor () in
  assert (Float.(factor ~stability:10 () < base && factor ~stability:0 () > base));
  assert (Float.(factor ~stability:50 () = factor ~stability:10 ()));
  assert (Float.(factor ~score_drop:100 () > base && factor ~score_drop:(-50) () < base));
  assert (Float.(factor ~score_drop:30000 () = factor ~score_drop:208 ()));
  assert (Float.(factor ~best_effort:0.95 () < base && factor ~best_effort:0.2 () > base))
;;
