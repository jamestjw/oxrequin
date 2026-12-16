open Base
module P = Position.Position
module T = Types.Types
module S = Search

type t =
  { pos : P.t
  ; max_depth : int
  ; move_overhead : int
  }

let send_response msg =
  Stdlib.print_endline msg;
  Stdlib.flush Stdlib.stdout
;;

let handle_uci () =
  send_response "id name requin";
  send_response "id author James Tan";
  send_response "option name Move Overhead type spin default 30 min 0 max 5000";
  send_response "option name Threads type spin default 1 min 1 max 1024";
  send_response "option name Hash type spin default 16 min 1 max 33554432";
  send_response "option name SyzygyPath type string default <empty>";
  send_response "option name UCI_ShowWDL type check default false";
  send_response "uciok"
;;

let handle_isready () = send_response "readyok"
let format_move m = if T.move_is_none m then "0000" else T.show_move m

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
  List.fold_result moves ~init:pos ~f:(fun pos word ->
    match
      List.find (Movegen.MoveGen.generate_legal pos) ~f:(fun m ->
        String.equal word (T.show_move m))
    with
    | Some move -> Ok (P.do_move' pos move)
    | None -> Error ("Illegal move " ^ word))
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

let handle_go { pos; max_depth; move_overhead } args =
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
  let last_info : S.info option ref = ref None in
  let on_info info = last_info := Some info in
  let on_pv pv_info =
    let { S.depth; S.pv } = pv_info in
    let pv_str = String.concat ~sep:" " @@ List.map pv ~f:T.show_move in
    match !last_info with
    | Some { depth = info_depth; score; nodes; nps; tthit; cut; _ }
      when info_depth = depth ->
      send_response
        (Printf.sprintf
           "info depth %d %s nodes %d nps %d tthit %d cut %d pv %s"
           depth
           (format_uci_score score)
           nodes
           nps
           tthit
           cut
           pv_str)
    | _ -> send_response (Printf.sprintf "info depth %d pv %s" depth pv_str)
  in
  let instrumentation = { S.on_info; S.on_pv } in
  let best_move = S.get_best_move ~instrumentation ?budget pos max_depth in
  send_response (Printf.sprintf "bestmove %s" (format_move best_move))
;;

let handle_setoption state args =
  let name, value =
    List.split_while args ~f:(fun word -> not (String.equal word "value"))
  in
  match name, value with
  | "name" :: name, [ "value"; n ]
    when String.equal (String.concat ~sep:" " name) "Move Overhead" ->
    (match Int.of_string_opt n with
     | Some n -> { state with move_overhead = Int.clamp_exn n ~min:0 ~max:5000 }
     | None -> state)
  | _ -> state
;;

let handle_line state line =
  let parts = Utils.words line in
  match parts with
  | "uci" :: _ ->
    handle_uci ();
    state
  | "isready" :: _ ->
    handle_isready ();
    state
  | "ucinewgame" :: _ -> { state with pos = P.from_start_pos }
  | "position" :: args ->
    (match parse_position args with
     | Ok pos -> { state with pos }
     | Error message ->
       send_response ("info string " ^ message);
       state)
  | "setoption" :: args -> handle_setoption state args
  | "go" :: args ->
    handle_go state args;
    state
  | "quit" :: _ -> Stdlib.exit 0
  | _ ->
    (* Silently ignore unknown commands as per UCI spec *)
    state
;;

let run () =
  let initial_state = { pos = P.from_start_pos; max_depth = 5; move_overhead = 30 } in
  let rec loop state =
    match Stdlib.read_line () with
    | line ->
      let new_state = handle_line state line in
      loop new_state
    | exception End_of_file -> Stdlib.exit 0
  in
  loop initial_state
;;
