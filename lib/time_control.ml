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
    let time, inc =
      if white_to_move then clock.wtime, clock.winc else clock.btime, clock.binc
    in
    Option.map time ~f:(fun time ->
      let avail = Int.max 1 (time - move_overhead_ms) in
      let mtg =
        Option.value_map clock.movestogo ~default:20 ~f:(Int.clamp_exn ~min:1 ~max:50)
      in
      let soft_ms = Int.max 1 (Int.min ((avail / mtg) + (inc * 3 / 4)) (avail / 2)) in
      let hard_ms = Int.max soft_ms (Int.min (soft_ms * 4) (avail / 2)) in
      { soft_ms; hard_ms })
;;
