open Base

type go =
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

let parse_go args =
  let rec scan go = function
    | key :: (value :: rest as tail) ->
      let n = Int.of_string_opt value in
      let inc = Option.value n ~default:0 in
      (match key with
       | "wtime" -> scan { go with wtime = n } rest
       | "btime" -> scan { go with btime = n } rest
       | "winc" -> scan { go with winc = inc } rest
       | "binc" -> scan { go with binc = inc } rest
       | "movestogo" -> scan { go with movestogo = n } rest
       | "movetime" -> scan { go with movetime = n } rest
       | _ -> scan go tail)
    | [] | [ _ ] -> go
  in
  scan
    { wtime = None; btime = None; winc = 0; binc = 0; movestogo = None; movetime = None }
    args
;;

let budget go ~white_to_move ~move_overhead_ms =
  match go.movetime with
  | Some movetime ->
    let ms = Int.max 1 (movetime - move_overhead_ms) in
    Some { soft_ms = ms; hard_ms = ms }
  | None ->
    let time, inc = if white_to_move then go.wtime, go.winc else go.btime, go.binc in
    Option.map time ~f:(fun time ->
      let avail = Int.max 1 (time - move_overhead_ms) in
      let mtg =
        Option.value_map go.movestogo ~default:30 ~f:(Int.clamp_exn ~min:1 ~max:50)
      in
      let soft_ms = Int.max 1 (Int.min ((avail / mtg) + (inc * 3 / 4)) (avail / 2)) in
      let hard_ms = Int.max soft_ms (Int.min (soft_ms * 4) (avail / 2)) in
      { soft_ms; hard_ms })
;;
