open Base
module P = Position.Position
module T = Types.Types
module S = Search
module TT = Transposition_table
module Atomic = Stdlib.Atomic
module Semaphore = Stdlib.Semaphore.Binary

let max_threads =
  Int.min Stdlib.Domain.max_domain_count (Stdlib.Domain.recommended_domain_count ())
;;

type running =
  { cancel : bool Atomic.t
  ; pondering : bool Atomic.t
  ; endless : bool
  ; bestmove_gate : Semaphore.t
  ; thread : Thread.t
  }

type t =
  { pos : P.t
  ; move_overhead : int
  ; hash_megabytes : int
  ; tt : TT.t
  ; network : Nnue.t option
  ; histories : History.t array
  ; pool : Search_pool.t
  ; running : running option
  }

let initial_state =
  { pos = P.from_start_pos
  ; move_overhead = 30
  ; hash_megabytes = TT.default_megabytes
  ; tt = TT.mk ()
  ; network = None
  ; histories = S.fresh_histories Search_pool.single
  ; pool = Search_pool.single
  ; running = None
  }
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
  ; ponder : bool
  }

let parse_go args =
  let ponder = List.mem args "ponder" ~equal:String.equal in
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
    | [] | [ _ ] -> { clock; depth; ponder }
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

type limits =
  { budget : Time_control.budget option
  ; max_depth : int
  ; endless : bool
  ; ponder : bool
  }

let limits { pos; move_overhead; _ } args =
  let { clock; depth; ponder } = parse_go args in
  let budget =
    Time_control.budget
      clock
      ~white_to_move:(P.is_white_to_move pos)
      ~move_overhead_ms:move_overhead
  in
  { budget
  ; max_depth = Option.value depth ~default:T.max_ply
  ; endless = Option.is_none depth && Option.is_none budget
  ; ponder
  }
;;

let handle_go
      ~send
      ~cancel
      ~pondering
      ~bestmove_gate
      { pos; tt; network; histories; pool; _ }
      { budget; max_depth; _ }
  =
  let last_pv = ref [] in
  let on_info (info : S.info) =
    last_pv := info.pv;
    send (format_info info)
  in
  let best_move =
    match
      S.get_best_move
        ?network
        ~tt
        ~histories
        ~pool
        ~cancel
        ~pondering
        ~on_info
        ?budget
        pos
        max_depth
    with
    | move -> move
    | exception exn ->
      send ("info string Search failed: " ^ Exn.to_string exn);
      (match !last_pv with
       | move :: _ -> move
       | [] ->
         List.hd (Movegen.MoveGen.generate_legal pos) |> Option.value ~default:T.none_move)
  in
  let ponder =
    match !last_pv with
    | move :: reply :: _ when T.equal_move move best_move ->
      " ponder " ^ format_move reply
    | _ -> ""
  in
  (* UCI forbids a move from an endless search before [stop], or from a pondering
     one before [ponderhit] or [stop], even after the last depth. *)
  Semaphore.acquire bestmove_gate;
  send ("bestmove " ^ format_move best_move ^ ponder)
;;

let handle_setoption ~send ~line state args =
  let name, value =
    List.split_while args ~f:(fun word -> not (String.equal word "value"))
  in
  let path () =
    match value with
    | [] -> ""
    | _ ->
      let start = String.substr_index_exn line ~pattern:"value" + String.length "value" in
      String.drop_prefix line start |> String.strip
  in
  match name, value with
  | [ "name"; name ], _ when String.Caseless.equal name "EvalFile" ->
    let switch network description =
      TT.clear state.tt;
      P.set_static_eval state.pos T.value_none;
      send ("info string EvalFile " ^ description);
      { state with network; histories = S.fresh_histories state.pool }
    in
    (match path () with
     | "" | "<empty>" -> switch None "classical"
     | eval_file ->
       (match Nnue.load eval_file with
        | Ok network -> switch (Some network) (Nnue.fingerprint network)
        | Error message ->
          send ("info string EvalFile error: " ^ message);
          state))
  | [ "name"; name ], [ "value"; n ] when String.Caseless.equal name "Threads" ->
    (match Int.of_string_opt n with
     | None -> state
     | Some n ->
       let threads = Int.clamp_exn n ~min:1 ~max:max_threads in
       if threads = Search_pool.size state.pool
       then state
       else (
         Search_pool.close state.pool;
         let pool =
           match Search_pool.create threads with
           | pool -> pool
           | exception (Failure _ | Sys_error _) ->
             send "info string Cannot start search workers, using one thread";
             Search_pool.single
         in
         { state with pool; histories = S.fresh_histories pool }))
  | "name" :: name, [ "value"; n ]
    when String.equal (String.concat ~sep:" " name) "Move Overhead" ->
    (match Int.of_string_opt n with
     | Some n -> { state with move_overhead = Int.clamp_exn n ~min:0 ~max:5000 }
     | None -> state)
  | [ "name"; name ], [ "value"; n ] when String.Caseless.equal name "Hash" ->
    (match Int.of_string_opt n with
     | None -> state
     | Some n ->
       let hash_megabytes = Int.clamp_exn n ~min:1 ~max:TT.max_megabytes in
       if hash_megabytes = state.hash_megabytes
       then state
       else (
         match TT.mk ~megabytes:hash_megabytes () with
         | tt -> { state with hash_megabytes; tt }
         | exception Out_of_memory ->
           send "info string Cannot allocate the hash table, keeping the current one";
           state))
  | [ "name"; "SyzygyPath" ], _ ->
    let message =
      match Syzygy.set_path (path ()) with
      | Disabled -> "Syzygy disabled"
      | Unavailable -> "Syzygy unavailable in this build"
      | No_tables -> "No Syzygy tables found"
      | Ready largest -> Printf.sprintf "Syzygy loaded (up to %d pieces)" largest
    in
    send ("info string " ^ message);
    state
  | _ -> state
;;

let finish ?(stop = false) state =
  match state.running with
  | None -> state
  | Some { cancel; pondering; endless; bestmove_gate; thread } ->
    if stop || endless || Atomic.get pondering then Atomic.set cancel true;
    Semaphore.release bestmove_gate;
    Thread.join thread;
    { state with running = None }
;;

let ponderhit state =
  Option.iter state.running ~f:(fun { pondering; endless; bestmove_gate; _ } ->
    if Atomic.exchange pondering false && not endless then Semaphore.release bestmove_gate)
;;

let name ~release =
  match release with
  | "" -> "requin"
  | release -> "requin " ^ release
;;

let dispatch ?(default_eval_file = "<empty>") ~send state line =
  match Utils.words line with
  | "isready" :: _ ->
    send "readyok";
    Some state
  | "stop" :: _ -> Some (finish ~stop:true state)
  | "ponderhit" :: _ ->
    ponderhit state;
    Some state
  | "uci" :: _ ->
    let name = name ~release:Version.release in
    (match state.network with
     | None -> send ("id name " ^ name)
     | Some network -> send ("id name " ^ name ^ " NNUE " ^ Nnue.fingerprint network));
    send "id author James Tan";
    send "option name Move Overhead type spin default 30 min 0 max 5000";
    send
      (Printf.sprintf "option name Threads type spin default 1 min 1 max %d" max_threads);
    send
      (Printf.sprintf
         "option name Hash type spin default %d min 1 max %d"
         TT.default_megabytes
         TT.max_megabytes);
    send "option name Ponder type check default false";
    send ("option name EvalFile type string default " ^ default_eval_file);
    send ("option name SyzygyPath type string default " ^ syzygy_path);
    send "option name UCI_ShowWDL type check default false";
    send "uciok";
    Some state
  | "ucinewgame" :: _ ->
    let state = finish state in
    TT.clear state.tt;
    Some { state with pos = P.from_start_pos; histories = S.fresh_histories state.pool }
  | "position" :: args ->
    let state = finish state in
    (match parse_position args with
     | Ok pos -> Some { state with pos }
     | Error message ->
       send ("info string " ^ message);
       Some state)
  | "setoption" :: args -> Some (handle_setoption ~send ~line (finish state) args)
  | "go" :: args ->
    let state = finish state in
    let limits = limits state args in
    let { endless; ponder; _ } = limits in
    let cancel = Atomic.make false in
    let pondering = Atomic.make ponder in
    let bestmove_gate = Semaphore.make (not (endless || ponder)) in
    let thread =
      Thread.create (handle_go ~send ~cancel ~pondering ~bestmove_gate state) limits
    in
    let running = Some { cancel; pondering; endless; bestmove_gate; thread } in
    Some { state with running }
  | "quit" :: _ ->
    Search_pool.close (finish state).pool;
    None
  | _ -> Some state
;;

let handle_line ~send state line = Option.map (dispatch ~send state line) ~f:finish

let run ?startup_network () =
  let default_eval_file, network =
    match startup_network with
    | None -> "<empty>", None
    | Some (eval_file, network) -> eval_file, Some network
  in
  if not (String.equal syzygy_path "<empty>")
  then ignore (Syzygy.set_path syzygy_path : Syzygy.path_status);
  let output = Stdlib.Mutex.create () in
  let send line = Stdlib.Mutex.protect output (fun () -> Stdlib.print_endline line) in
  let rec loop state =
    match Stdlib.read_line () with
    | line ->
      (match dispatch ~default_eval_file ~send state line with
       | Some next -> loop next
       | None -> ())
    | exception End_of_file -> Search_pool.close (finish state).pool
  in
  loop { initial_state with network }
;;
