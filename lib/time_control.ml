open Base

type clock =
  { wtime : int option
  ; btime : int option
  ; winc : int
  ; binc : int
  ; movestogo : int option
  ; movetime : int option
  }

type budget =
  { soft_ms : int
  ; hard_ms : int
  }

let budget clock ~white_to_move ~move_overhead_ms =
  match clock.movetime with
  | Some movetime ->
    let ms = Int.max 1 (movetime - move_overhead_ms) in
    Some { soft_ms = ms; hard_ms = ms }
  | None ->
    let time, increment_ms =
      if white_to_move then clock.wtime, clock.winc else clock.btime, clock.binc
    in
    Option.map time ~f:(fun time ->
      let available_ms = Int.max 1 (time - move_overhead_ms) in
      let moves_to_go =
        Option.value_map clock.movestogo ~default:20 ~f:(Int.clamp_exn ~min:1 ~max:50)
      in
      let half_time_cap_ms = available_ms / 2 in
      let target_ms = (available_ms / moves_to_go) + (increment_ms * 3 / 4) in
      let soft_ms = Int.max 1 (Int.min target_ms half_time_cap_ms) in
      let hard_ms = Int.max soft_ms (Int.min (soft_ms * 4) half_time_cap_ms) in
      { soft_ms; hard_ms })
;;

let soft_scale ~stability ~score_drop ~best_effort =
  let stable = 1.2 -. (0.04 *. Float.of_int (Int.min 10 stability)) in
  let falling =
    Float.clamp_exn (1. +. (Float.of_int score_drop /. 416.)) ~min:0.85 ~max:1.5
  in
  let effort = Float.max 0.5 ((2. *. (1. -. best_effort)) +. 0.4) in
  0.86 *. stable *. falling *. effort
;;
