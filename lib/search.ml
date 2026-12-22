open Base
module P = Position.Position
module M = Movegen.MoveGen
module T = Types.Types
module K = Killer
module TT = Transposition_table
module Eval = Evaluation
module Atomic = Stdlib.Atomic

let null_move_reduction = 3
let qsearch_check_depth = 1
let qsearch_quiet_check_plies = 2
let qsearch_delta_margin = T.queen_value + T.pawn_value
let qsearch_see_threshold = T.pawn_value
let lmr_depth_threshold = 3
let lmr_move_threshold = 3
let root_search_ply = 1
let reverse_futility_max_depth = 6
let reverse_futility_margin depth = 170 * depth

let lmr_reduction remaining_depth move_index =
  let reduction =
    0.75
    +. (Float.log (Float.of_int remaining_depth)
        *. Float.log (Float.of_int move_index)
        /. 2.25)
    |> Stdlib.int_of_float
    |> Int.max 1
    |> Int.min 8
  in
  Int.min (remaining_depth - 1) reduction
;;

let history_lmr_bonus history_score = if history_score >= 2000 then 1 else 0

let lmp_move_threshold = function
  | 2 -> 4
  | _ -> Int.max_value
;;

(* TODO: Tune aspiration window size based on fail rate. *)
let aspiration_window = 100
let initial_alpha = -T.value_mate - 1
let initial_beta = T.value_mate + 1

let score_is_resolved_mate score completed_depth =
  let mate_distance = T.value_mate - Int.abs score in
  Int.abs score > T.value_mate_in_max_ply && mate_distance <= completed_depth
;;

module Stop = struct
  exception Out_of_time

  type t =
    { deadline : float
    ; cancel : bool Atomic.t
    ; publish : unit -> unit
    ; mutable ticks : int
    }

  let unlimited () =
    { deadline = Float.infinity; cancel = Atomic.make false; publish = ignore; ticks = 0 }
  ;;

  let tick t =
    t.ticks <- t.ticks + 1;
    if t.ticks land 2047 = 0
    then (
      t.publish ();
      if Atomic.get t.cancel || Float.(Unix.gettimeofday () >= t.deadline)
      then raise Out_of_time)
  ;;
end

type stats =
  { mutable nodes : int
  ; mutable qnodes : int
  ; mutable seldepth : int
  ; mutable cutoffs : int
  ; mutable tt_probes : int
  ; mutable tt_hits : int
  ; mutable tbhits : int
  ; pawn_table : Pawns.table
  ; mutable lmr_attempts : int
  ; mutable lmr_reruns : int
  ; search_fail_high_stage : int array
  ; search_fail_high_index : int array
  ; search_fail_high_depth : int array
  ; mutable stop : Stop.t
  }

let static_eval stats pos is_white =
  let offset = if is_white then 1 else -1 in
  offset * P.static_eval pos ~compute:(Eval.evaluate ~pawn_table:stats.pawn_table)
;;

type info =
  { depth : int
  ; pv : T.move list
  ; score : int
    (* Cumulative work for this search, including failed aspiration attempts.
     [nodes] counts both main-search and quiescence function entries. *)
  ; nodes : int
  ; main_nodes : int
  ; qnodes : int
  ; seldepth : int
  ; elapsed : float
  ; nps : int
  ; aspiration_retries : int
  ; aspiration_nodes : int
  ; tthit : int
  ; tbhits : int
  ; cut : int
  ; lmr : int
  ; lmr_re : int
  ; fh_stage : int array
  ; fh_index : int array
  ; fh_depth : int array
  }

let fail_high_index_bucket_count = 6

let fail_high_index_bucket idx =
  if idx <= 0
  then 0
  else if idx = 1
  then 1
  else if idx = 2
  then 2
  else if idx <= 4
  then 3
  else if idx <= 8
  then 4
  else 5
;;

let fail_high_index_bucket_name = function
  | 0 -> "0"
  | 1 -> "1"
  | 2 -> "2"
  | 3 -> "3-4"
  | 4 -> "5-8"
  | 5 -> "9+"
  | _ -> invalid_arg "unknown fail-high index bucket"
;;

let record_search_fail_high stats stage idx remaining_depth =
  stats.search_fail_high_stage.(Move_picker.stage_to_enum stage)
  <- stats.search_fail_high_stage.(Move_picker.stage_to_enum stage) + 1;
  let index_bucket = fail_high_index_bucket idx in
  stats.search_fail_high_index.(index_bucket)
  <- stats.search_fail_high_index.(index_bucket) + 1;
  let depth_bucket = Int.min remaining_depth T.max_ply in
  stats.search_fail_high_depth.(depth_bucket)
  <- stats.search_fail_high_depth.(depth_bucket) + 1
;;

let mk_stats ?(stop = Stop.unlimited ()) () =
  { nodes = 0
  ; qnodes = 0
  ; seldepth = 0
  ; cutoffs = 0
  ; tt_probes = 0
  ; tt_hits = 0
  ; tbhits = 0
  ; pawn_table = Pawns.create ()
  ; lmr_attempts = 0
  ; lmr_reruns = 0
  ; search_fail_high_stage = Array.create ~len:Move_picker.stage_count 0
  ; search_fail_high_index = Array.create ~len:fail_high_index_bucket_count 0
  ; search_fail_high_depth = Array.create ~len:(T.max_ply + 1) 0
  ; stop
  }
;;

let pv_from_tt (pos : P.t) tt max_len =
  (* TODO: Build PV from search return instead of TT. *)
  let rec loop pos acc remaining =
    if remaining <= 0 || P.rule50_count pos >= 100 || P.is_threefold_repetition pos
    then List.rev acc
    else (
      match TT.probe tt (P.key pos) with
      | None -> List.rev acc
      | Some entry when T.move_not_none entry.move && P.legal pos entry.move ->
        loop (P.do_move' pos entry.move) (entry.move :: acc) (remaining - 1)
      | Some _ -> List.rev acc)
  in
  loop pos [] max_len
;;

let rec qsearch
          pos
          alpha
          beta
          is_white
          ply
          ~(stats : stats)
          ~quiet_check_plies
          ~check_depth
  =
  stats.qnodes <- stats.qnodes + 1;
  if ply > stats.seldepth then stats.seldepth <- ply;
  Stop.tick stats.stop;
  (* The in-check branch below recurses through quiet evasions, so repetition
     and 50-move draws are reachable inside qsearch and must be scored. *)
  if P.is_draw pos ply
  then T.value_draw
  else (
    let search_moves ~check_depth alpha moves =
      let rec loop alpha = function
        | [] -> alpha
        | m :: rest ->
          let score =
            -qsearch
               (P.do_move' pos m)
               (-beta)
               (-alpha)
               (not is_white)
               (ply + 1)
               ~stats
               ~quiet_check_plies:(quiet_check_plies - 1)
               ~check_depth
          in
          if score >= beta
          then (
            stats.cutoffs <- stats.cutoffs + 1;
            beta)
          else loop (Int.max alpha score) rest
      in
      loop alpha moves
    in
    if P.is_in_check pos
    then (
      match Move_picker.qsearch_evasions pos with
      | [] -> -(T.value_mate - ply)
      | _ when ply >= T.max_ply || check_depth <= 0 -> static_eval stats pos is_white
      | moves -> search_moves ~check_depth:(check_depth - 1) alpha moves)
    else if not (M.has_legal_non_check_move pos)
    then T.value_draw
    else if ply >= T.max_ply
    then static_eval stats pos is_white
    else (
      let stand_pat = static_eval stats pos is_white in
      let alpha = if stand_pat > alpha then stand_pat else alpha in
      if stand_pat >= beta
      then beta
      else if stand_pat + qsearch_delta_margin <= alpha
      then alpha
      else (
        let alpha =
          Move_picker.qsearch_captures pos ~see_threshold:qsearch_see_threshold
          |> search_moves ~check_depth:qsearch_check_depth alpha
        in
        if alpha >= beta || quiet_check_plies <= 0
        then alpha
        else
          search_moves
            ~check_depth:qsearch_check_depth
            alpha
            (Move_picker.qsearch_checks pos))))
;;

let rec pv_search
          pos
          curr_ply
          max_depth
          alpha
          beta
          is_white
          ply
          ~(stats : stats)
          ~tt
          ~killers
          ~is_null_window
          ~is_pv
          ~history_tbl
  =
  stats.nodes <- stats.nodes + 1;
  if ply > stats.seldepth then stats.seldepth <- ply;
  Stop.tick stats.stop;
  (* Mate scores are ply-relative (distance to mate). We normalize when storing
     so TT entries remain comparable across different search plies, and restore
     when reading. Distances must use [ply] (real distance from the root, +1
     per move) and never [curr_ply], which jumps by more than one under
     NMP/LMR reductions. *)
  let value_to_tt value ply =
    if value > T.value_mate_in_max_ply
    then value + ply
    else if value < T.value_mated_in_max_ply
    then value - ply
    else value
  in
  let value_from_tt value ply =
    if value > T.value_mate_in_max_ply
    then value - ply
    else if value < T.value_mated_in_max_ply
    then value + ply
    else value
  in
  let is_draw = P.is_draw pos ply in
  let at_ply_limit = ply >= T.max_ply || curr_ply >= T.max_ply in
  let wdl = if is_draw || at_ply_limit then None else Syzygy.probe pos in
  match wdl with
  | Some wdl ->
    stats.tbhits <- stats.tbhits + 1;
    let in_check = P.is_in_check pos in
    let has_move =
      if in_check
      then not (List.is_empty (Move_picker.qsearch_evasions pos))
      else M.has_legal_non_check_move pos
    in
    if not has_move
    then if in_check then T.mated_in ply else T.value_draw
    else (
      match wdl with
      | Loss -> -T.value_tb
      | Draw -> T.value_draw
      | Win -> T.value_tb)
  | None when is_draw -> T.value_draw
  | None when at_ply_limit -> static_eval stats pos is_white
  | None ->
    stats.tt_probes <- stats.tt_probes + 1;
    let tt_entry = TT.probe tt (P.key pos) in
    let eval_value_from_tt = function
      | Some { TT.eval_value; _ } when eval_value <> T.value_none -> Some eval_value
      | _ -> None
    in
    let get_eval_value tt_entry =
      match eval_value_from_tt tt_entry with
      | Some eval_value ->
        P.set_static_eval pos ((if is_white then 1 else -1) * eval_value);
        eval_value
      | None -> static_eval stats pos is_white
    in
    let is_in_check = P.is_in_check pos in
    let curr_ply =
      if is_in_check && ply < 2 * (max_depth + 1) then curr_ply - 1 else curr_ply
    in
    let remaining_depth = max_depth - curr_ply in
    (* All consumers of the static eval (NMP, RFP, TT eval slot) are gated on
       not being in check, so don't pay for an eval here when in check. *)
    let eval_value = if is_in_check then T.value_none else get_eval_value tt_entry in
    (* For the pruning gates (RFP, NMP), refine the static eval with the TT
       value when its bound supports the direction: the search result is more
       reliable than the eval in tactical positions (e.g. a side that is only
       material down but getting mated). The raw [eval_value] is what gets
       stored in the TT eval slot, never this corrected value. *)
    let pruning_eval =
      match tt_entry with
      | Some entry
        when (not is_in_check)
             && entry.value <> T.value_none
             && not (TT.equal_bound entry.bound TT.BOUND_NONE) ->
        let tt_value = value_from_tt entry.value ply in
        (match entry.bound with
         | TT.BOUND_EXACT -> tt_value
         | TT.BOUND_LOWER when tt_value > eval_value -> tt_value
         | TT.BOUND_UPPER when tt_value < eval_value -> tt_value
         | _ -> eval_value)
      | _ -> eval_value
    in
    let has_non_pawn_material =
      P.non_pawn_material_for_colour pos (P.side_to_move pos) > 0
    in
    let maybe_attempt_nmp pos =
      let may_do_nmp =
        (* TODO: check for zugzwang, we could do something simple like check if there
        are only kings and pawns *)
        remaining_depth >= null_move_reduction
        && (not is_in_check)
        && (not is_pv)
        && has_non_pawn_material
        && pruning_eval >= beta
        (* Add the following conditions
       - !is_cut_node, we are likely to get a cut off in, don't risk it
       - !(static eval > beta + 50 centipawns), because the position is so good, we are likely to get a cutoff anyway *)
      in
      if may_do_nmp
      then (
        let score =
          -1
          * pv_search
              (P.do_null_move pos)
              (curr_ply + 1 + null_move_reduction)
              max_depth
              (-beta)
              (-beta + 1)
              (not is_white)
              (ply + 1)
              ~stats
              ~tt
              ~killers
              ~is_null_window:true
              ~is_pv:false
              ~history_tbl
        in
        if score >= beta then Some score else None)
      else None
    in
    let search_with_ply move alpha beta extra_ply ~is_null_window ~is_pv =
      -1
      * pv_search
          (P.do_move' pos move)
          (curr_ply + 1 + extra_ply)
          max_depth
          (-beta)
          (-alpha)
          (not is_white)
          (ply + 1)
          ~stats
          ~tt
          ~killers
          ~is_null_window
          ~is_pv
          ~history_tbl
    in
    let search move alpha beta ~is_null_window ~is_pv =
      search_with_ply move alpha beta 0 ~is_null_window ~is_pv
    in
    let do_move (alpha, best_move, idx, quiet_moves) stage move =
      let is_quiet = not (P.is_capture pos move || T.is_promotion move) in
      let can_lmp =
        (* Skip very late quiet moves in shallow non-PV null-window nodes
         because they are unlikely to raise alpha. *)
        is_null_window
        && (not is_pv)
        && (not is_in_check)
        && is_quiet
        && remaining_depth = 2
        && idx >= lmp_move_threshold remaining_depth
      in
      if can_lmp
      then Continue_or_stop.Continue (alpha, best_move, idx + 1, quiet_moves)
      else (
        let score =
          if idx = 0
          then search move alpha beta ~is_null_window:false ~is_pv
          else (
            (* Search with null window, i.e. with [alpha , alpha + 1] *)
            (* Since this isn't the first move, by definition it isn't in the PV *)
            let can_lmr =
              (not is_pv)
              && (not is_in_check)
              && remaining_depth >= lmr_depth_threshold
              && idx >= lmr_move_threshold
              && is_quiet
            in
            let score =
              if can_lmr
              then (
                stats.lmr_attempts <- stats.lmr_attempts + 1;
                let history_score =
                  History.get history_tbl move (P.moved_piece_exn pos move)
                in
                let reduction =
                  Int.max
                    0
                    (lmr_reduction remaining_depth idx - history_lmr_bonus history_score)
                in
                let reduced_score =
                  search_with_ply
                    move
                    alpha
                    (alpha + 1)
                    reduction
                    ~is_null_window:true
                    ~is_pv:false
                in
                if reduced_score > alpha
                then (
                  stats.lmr_reruns <- stats.lmr_reruns + 1;
                  search move alpha (alpha + 1) ~is_null_window:true ~is_pv:false)
                else reduced_score)
              else search move alpha (alpha + 1) ~is_null_window:true ~is_pv:false
            in
            if score > alpha && beta - alpha > 1
            then
              (* re-search with full window *)
              search move alpha beta ~is_null_window:false ~is_pv:false
            else score)
        in
        if score >= beta
        then (
          stats.cutoffs <- stats.cutoffs + 1;
          record_search_fail_high stats stage idx remaining_depth;
          if
            T.move_is_ok move
            && is_quiet
            && not (T.equal_move_type (T.get_move_type move) T.CASTLING)
          then (
            K.add_killer killers ply move;
            History.update history_tbl move remaining_depth (P.moved_piece_exn pos move);
            List.iter quiet_moves ~f:(fun quiet_move ->
              History.penalize
                history_tbl
                quiet_move
                remaining_depth
                (P.moved_piece_exn pos quiet_move)));
          TT.store
            tt
            ~key:(P.key pos)
            ~m:move
            ~depth:remaining_depth
            ~eval_value
            ~value:(value_to_tt score ply)
            ~bound:TT.BOUND_LOWER;
          Continue_or_stop.Stop beta)
        else if score > alpha
        then
          Continue_or_stop.Continue
            ( score
            , Some move
            , idx + 1
            , if is_quiet then move :: quiet_moves else quiet_moves )
        else if not is_quiet
        then Continue_or_stop.Continue (alpha, best_move, idx + 1, quiet_moves)
        else Continue_or_stop.Continue (alpha, best_move, idx + 1, move :: quiet_moves))
    in
    let process_tt_entry depth (tt_entry : TT.entry option) =
      match tt_entry with
      | Some tt_entry ->
        stats.tt_hits <- stats.tt_hits + 1;
        let tt_value = value_from_tt tt_entry.value ply in
        (* No TT cutoffs at PV nodes: a truncated PV node returns a score the
           parent treats as exact while the line below it is lost. *)
        (match (not is_pv) && tt_entry.depth >= depth, tt_entry.bound with
         | true, TT.BOUND_EXACT -> Some tt_value
         | true, TT.BOUND_LOWER when tt_value >= beta -> Some tt_value
         | true, TT.BOUND_UPPER when tt_value <= alpha -> Some tt_value
         | _ -> None)
      | None -> None
    in
    (* The TT cutoff applies at every depth: entries are stored with depth >= 1,
       so a hit always satisfies the depth condition of a qsearch-bound node. *)
    match process_tt_entry remaining_depth tt_entry with
    | Some score -> score
    | None ->
      if remaining_depth <= 0
      then
        qsearch
          pos
          alpha
          beta
          is_white
          ply
          ~stats
          ~quiet_check_plies:qsearch_quiet_check_plies
          ~check_depth:qsearch_check_depth
      else if
        (not is_in_check)
        && (not is_pv)
        && remaining_depth <= reverse_futility_max_depth
        && has_non_pawn_material
        && beta > T.value_mated_in_max_ply
        && pruning_eval >= beta + reverse_futility_margin remaining_depth
      then beta
      else (
        match maybe_attempt_nmp pos with
        | Some score -> score
        | None ->
          let hash_move =
            Option.bind tt_entry ~f:(fun entry ->
              if T.move_not_none entry.move && P.legal pos entry.move
              then Some entry.move
              else None)
          in
          let finish (score, best_move, count, _) =
            if count = 0
            then if is_in_check then -(T.value_mate - ply) else T.value_draw
            else (
              (match best_move, is_null_window with
               | Some m, false ->
                 TT.store
                   tt
                   ~key:(P.key pos)
                   ~m
                   ~depth:remaining_depth
                   ~eval_value
                   ~value:(value_to_tt score ply)
                   ~bound:TT.BOUND_EXACT
               | None, _ ->
                 (* It's fine to set an upper bound even if we are doing a null move search *)
                 TT.store
                   tt
                   ~key:(P.key pos)
                   ~m:T.none_move
                   ~depth:remaining_depth
                   ~eval_value
                   ~value:(value_to_tt score ply)
                   ~bound:TT.BOUND_UPPER
               | _ -> ());
              score)
          in
          Move_picker.fold_until
            pos
            ~history_tbl
            ~hash_move
            ~killer_moves:(K.get_killers killers ply)
            ~init:(alpha, None, 0, [])
            ~f:do_move
            ~finish)
;;

type counts =
  { main : int
  ; quiescence : int
  ; probes : int
  ; hits : int
  ; tb : int
  ; cuts : int
  }

let counts (stats : stats) =
  { main = stats.nodes
  ; quiescence = stats.qnodes
  ; probes = stats.tt_probes
  ; hits = stats.tt_hits
  ; tb = stats.tbhits
  ; cuts = stats.cutoffs
  }
;;

let totals stats helpers =
  Array.fold helpers ~init:(counts stats) ~f:(fun a progress ->
    let b = Atomic.get progress in
    { main = a.main + b.main
    ; quiescence = a.quiescence + b.quiescence
    ; probes = a.probes + b.probes
    ; hits = a.hits + b.hits
    ; tb = a.tb + b.tb
    ; cuts = a.cuts + b.cuts
    })
;;

type search =
  { tt : TT.t
  ; start : float
  ; cpu_start : float
  ; deadline : float
  ; cancel : bool Atomic.t
  ; helpers : counts Atomic.t array
  }

type worker =
  | Main of (info -> unit)
  | Helper of counts Atomic.t

let run_worker search worker ~soft_s pos moves max_depth =
  let tt = search.tt in
  let stats = mk_stats () in
  let publish () =
    match worker with
    | Main _ -> ()
    | Helper progress -> Atomic.set progress (counts stats)
  in
  let stop =
    { Stop.deadline = search.deadline; cancel = search.cancel; publish; ticks = 0 }
  in
  let nodes () = stats.nodes + stats.qnodes in
  let aspiration_retries = ref 0 in
  let aspiration_nodes = ref 0 in
  let best_so_far = ref None in
  let report curr_depth best_move best_score =
    match worker with
    | Helper _ -> publish ()
    | Main on_info ->
      let total = totals stats search.helpers in
      let elapsed =
        Float.max
          0.000001
          (if Array.is_empty search.helpers
           then Stdlib.Sys.time () -. search.cpu_start
           else Unix.gettimeofday () -. search.start)
      in
      let nodes = total.main + total.quiescence in
      let nps = Int.of_float (Float.of_int nodes /. elapsed) in
      let tthit = if total.probes = 0 then 0 else total.hits * 100 / total.probes in
      let cut = if nodes = 0 then 0 else total.cuts * 100 / nodes in
      let pv = best_move :: pv_from_tt (P.do_move' pos best_move) tt curr_depth in
      on_info
        { depth = curr_depth + 1
        ; pv
        ; score = best_score
        ; nodes
        ; main_nodes = total.main
        ; qnodes = total.quiescence
        ; seldepth = stats.seldepth
        ; elapsed
        ; nps
        ; aspiration_retries = !aspiration_retries
        ; aspiration_nodes = !aspiration_nodes
        ; tthit
        ; tbhits = total.tb
        ; cut
        ; lmr = stats.lmr_attempts
        ; lmr_re = stats.lmr_reruns
        ; fh_stage = Array.copy stats.search_fail_high_stage
        ; fh_index = Array.copy stats.search_fail_high_index
        ; fh_depth = Array.copy stats.search_fail_high_depth
        }
  in
  let rec iterative_deepening curr_depth moves killers history_tbl prev_score =
    if curr_depth < max_depth
    then (
      (match worker with
       | Main _ -> TT.new_search tt
       | Helper _ -> ());
      History.decay history_tbl;
      let alpha, beta =
        match prev_score with
        | None -> initial_alpha, initial_beta
        | Some score ->
          let a = score - aspiration_window in
          let b = score + aspiration_window in
          a, b
      in
      if curr_depth = 1 then stats.stop <- stop;
      let nodes_before = nodes () in
      let root_search_move move alpha beta ~is_null_window ~is_pv =
        -pv_search
           (P.do_move' pos move)
           0
           curr_depth
           (-beta)
           (-alpha)
           (not (P.is_white_to_move pos))
           root_search_ply
           ~stats
           ~tt
           ~killers
           ~is_null_window
           ~history_tbl
           ~is_pv
      in
      let first_move = List.hd_exn moves in
      let first_score =
        root_search_move first_move alpha beta ~is_null_window:false ~is_pv:true
      in
      let rest_moves = List.tl_exn moves in
      let rec search_root_moves best_move best_score move_scores = function
        | [] -> List.rev move_scores, best_move, best_score
        | move :: rest ->
          let alpha = best_score in
          let probe_score =
            root_search_move move alpha (alpha + 1) ~is_null_window:true ~is_pv:false
          in
          let score =
            (* Fail-hard: a probe returning exactly alpha means the move failed
               low, so only a strictly greater score warrants a full-window
               re-search. *)
            if probe_score > alpha && beta - alpha > 1
            then root_search_move move alpha beta ~is_null_window:false ~is_pv:true
            else probe_score
          in
          if score > best_score
          then search_root_moves move score ((move, score) :: move_scores) rest
          else search_root_moves best_move best_score ((move, score) :: move_scores) rest
      in
      let move_scores, best_move, best_score =
        search_root_moves first_move first_score [ first_move, first_score ] rest_moves
      in
      let sorted_moves =
        List.stable_sort move_scores ~compare:(fun (_, s1) (_, s2) -> compare s2 s1)
      in
      if Option.is_some prev_score && (best_score <= alpha || best_score >= beta)
      then (
        (* Retain the failed attempt's work before re-searching this depth. *)
        Int.incr aspiration_retries;
        aspiration_nodes := !aspiration_nodes + (nodes () - nodes_before);
        iterative_deepening curr_depth moves killers history_tbl None)
      else (
        report curr_depth best_move best_score;
        let sorted_moves = sorted_moves |> List.map ~f:fst in
        best_so_far := Some best_move;
        (* The next depth costs about as much as all earlier depths combined, so
           it cannot finish inside the soft limit once half of it is spent. *)
        if
          score_is_resolved_mate best_score (curr_depth + 1)
          || Atomic.get search.cancel
          || Float.(2. *. (Unix.gettimeofday () -. search.start) >= soft_s)
        then best_move
        else
          iterative_deepening
            (curr_depth + 1)
            sorted_moves
            killers
            history_tbl
            (Some best_score)))
    else List.hd_exn moves
  in
  match iterative_deepening 0 moves (Killer.mk ()) (History.mk ()) None with
  | move -> move
  | exception Stop.Out_of_time -> Option.value !best_so_far ~default:(List.hd_exn moves)
;;

let get_best_move
      ?(pool = Search_pool.single)
      ?(cancel = Atomic.make false)
      ?(on_info : info -> unit = ignore)
      ?(budget : Time_control.budget option)
      ?(tt = TT.mk ())
      (pos : P.t)
      max_depth
  =
  if max_depth <= 0 then invalid_arg "depth needs to be > 0";
  let cpu_start = Stdlib.Sys.time () in
  let start = Unix.gettimeofday () in
  let moves = M.generate_legal pos in
  if List.is_empty moves
  then T.none_move
  else (
    let soft_s, deadline =
      match budget with
      | None -> Float.infinity, Float.infinity
      | Some { soft_ms; hard_ms } ->
        Float.of_int soft_ms /. 1000., start +. (Float.of_int hard_ms /. 1000.)
    in
    let size = Search_pool.size pool in
    TT.set_shared tt (size > 1);
    let helpers =
      Array.init (size - 1) ~f:(fun _ ->
        Atomic.make { main = 0; quiescence = 0; probes = 0; hits = 0; tb = 0; cuts = 0 })
    in
    let search = { tt; start; cpu_start; deadline; cancel; helpers } in
    let helper id =
      let worker = Helper helpers.(id - 1) in
      match run_worker search worker ~soft_s:Float.infinity pos moves max_depth with
      | _ -> ()
      | exception exn ->
        Atomic.set cancel true;
        raise exn
    in
    Search_pool.run pool ~helper ~main:(fun () ->
      Exn.protect
        ~f:(fun () -> run_worker search (Main on_info) ~soft_s pos moves max_depth)
        ~finally:(fun () -> Atomic.set cancel true)))
;;
