open Base
module P = Position.Position
module T = Types.Types
module S = Search
module TT = Transposition_table

type t =
  { pos : P.t
  ; max_depth : int
  ; move_overhead : int
  ; tt : TT.t
  }

let initial_state =
  { pos = P.from_start_pos; max_depth = 5; move_overhead = 30; tt = TT.mk () }
;;

let syzygy_path =
  match Stdlib.Sys.getenv_opt "OXREQUIN_SYZYGY_PATH" with
  | Some path when not (String.is_empty path) -> path
  | _ -> "<empty>"
;;

let format_move m = if T.move_is_none m then "0000" else T.show_move m

let play_moves pos moves =
  List.fold_result moves ~init:pos ~f:(fun pos word ->
    match
      List.find (Movegen.MoveGen.generate_legal pos) ~f:(fun m ->
        String.equal word (T.show_move m))
    with
    | Some move -> Ok (P.do_move' pos move)
    | None -> Error ("Illegal move " ^ word))
;;

let parse_position args =
  let open Result.Let_syntax in
  let fields, rest =
    List.split_while args ~f:(fun word -> not (String.equal word "moves"))
  in
  let%bind pos =
    match fields with
    | [ "startpos" ] -> Ok P.from_start_pos
    | "fen" :: fen -> P.from_fen (String.concat ~sep:" " fen)
    | _ -> Error "Invalid position"
  in
  let moves = List.drop rest 1 in
  play_moves pos moves
;;

let score_to_centipawn score = score * 100 / T.pawn_value

let format_uci_score score =
  if Int.abs score > T.value_mate_in_max_ply
  then (
    let mate_plies = T.value_mate - Int.abs score in
    let mate_moves = (mate_plies + 1) / 2 in
    Printf.sprintf "score mate %d" (if score > 0 then mate_moves else -mate_moves))
  else Printf.sprintf "score cp %d" (score_to_centipawn score)
;;

type go_args =
  { clock : Time_control.clock
  ; depth : int option
  }

let parse_go args =
  let rec scan (clock : Time_control.clock) depth = function
    | key :: (value :: rest as tail) ->
      let n = Int.of_string_opt value in
      let inc = Option.value n ~default:0 in
      (match key with
       | "wtime" -> scan { clock with wtime = n } depth rest
       | "btime" -> scan { clock with btime = n } depth rest
       | "winc" -> scan { clock with winc = inc } depth rest
       | "binc" -> scan { clock with binc = inc } depth rest
       | "movestogo" -> scan { clock with movestogo = n } depth rest
       | "movetime" -> scan { clock with movetime = n } depth rest
       | "depth" ->
         scan clock (Option.filter n ~f:(fun n -> n > 0 && n <= T.max_ply)) rest
       | _ -> scan clock depth tail)
    | [] | [ _ ] -> { clock; depth }
  in
  scan
    { wtime = None; btime = None; winc = 0; binc = 0; movestogo = None; movetime = None }
    None
    args
;;

let format_info
      ({ depth; seldepth; score; nodes; nps; tthit; tbhits; cut; pv; _ } : S.info)
  =
  let tablebase_info = if tbhits = 0 then "" else Printf.sprintf " tbhits %d" tbhits in
  Printf.sprintf
    "info depth %d seldepth %d %s nodes %d nps %d tthit %d cut %d%s pv %s"
    depth
    seldepth
    (format_uci_score score)
    nodes
    nps
    tthit
    cut
    tablebase_info
    (String.concat ~sep:" " (List.map pv ~f:T.show_move))
;;

let handle_go ~send { pos; max_depth; move_overhead; tt } args =
  let { clock; depth } = parse_go args in
  let budget =
    Time_control.budget
      clock
      ~white_to_move:(P.is_white_to_move pos)
      ~move_overhead_ms:move_overhead
  in
  let max_depth =
    match depth, budget with
    | Some depth, _ -> depth
    | None, Some _ -> 64
    | None, None -> max_depth
  in
  let on_info info = send (format_info info) in
  let best_move = S.get_best_move ~on_info ?budget ~tt pos max_depth in
  send ("bestmove " ^ format_move best_move)
;;

let handle_setoption ~send ~line state args =
  let name, value =
    List.split_while args ~f:(fun word -> not (String.equal word "value"))
  in
  match name, value with
  | "name" :: name, [ "value"; n ]
    when String.equal (String.concat ~sep:" " name) "Move Overhead" ->
    (match Int.of_string_opt n with
     | Some n -> { state with move_overhead = Int.clamp_exn n ~min:0 ~max:5000 }
     | None -> state)
  | [ "name"; "SyzygyPath" ], _ ->
    let path =
      match value with
      | [] -> ""
      | _ ->
        let start =
          String.substr_index_exn line ~pattern:"value" + String.length "value"
        in
        String.drop_prefix line start |> String.strip
    in
    let message =
      match Syzygy.set_path path with
      | Disabled -> "Syzygy disabled"
      | Unavailable -> "Syzygy unavailable in this build"
      | No_tables -> "No Syzygy tables found"
      | Ready largest -> Printf.sprintf "Syzygy loaded (up to %d pieces)" largest
    in
    send ("info string " ^ message);
    state
  | _ -> state
;;

let handle_line ~send state line =
  match Utils.words line with
  | "uci" :: _ ->
    send "id name requin";
    send "id author James Tan";
    send "option name Move Overhead type spin default 30 min 0 max 5000";
    send "option name Threads type spin default 1 min 1 max 1024";
    send "option name Hash type spin default 16 min 1 max 33554432";
    send ("option name SyzygyPath type string default " ^ syzygy_path);
    send "option name UCI_ShowWDL type check default false";
    send "uciok";
    Some state
  | "isready" :: _ ->
    send "readyok";
    Some state
  | "ucinewgame" :: _ -> Some { state with pos = P.from_start_pos; tt = TT.mk () }
  | "position" :: args ->
    (match parse_position args with
     | Ok pos -> Some { state with pos }
     | Error message ->
       send ("info string " ^ message);
       Some state)
  | "setoption" :: args -> Some (handle_setoption ~send ~line state args)
  | "go" :: args ->
    handle_go ~send state args;
    Some state
  | "quit" :: _ -> None
  | _ -> Some state
;;

let run () =
  if not (String.equal syzygy_path "<empty>")
  then ignore (Syzygy.set_path syzygy_path : Syzygy.path_status);
  let rec loop state =
    match Stdlib.read_line () with
    | line ->
      (match handle_line ~send:Stdlib.print_endline state line with
       | Some next -> loop next
       | None -> ())
    | exception End_of_file -> ()
  in
  loop initial_state
;;
