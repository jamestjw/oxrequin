open Base
module P = Position.Position
module BB = Bitboard.Bitboard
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
let reverse_futility_margin depth = 174 * depth

let see_pruning_max_depth = 8

let see_threshold ~is_quiet depth =
  if is_quiet then -122 * depth else -52 * depth * depth
;;

let see_check_threshold depth = -173 * depth
let futility_max_depth = 8
let futility_max_reduced_depth = 5

let futility_margin reduced_depth history_score =
  29 + (93 * reduced_depth) + (history_score * 21 / 1000)
;;

let logs = Array.init 256 ~f:(fun n -> Float.log (Float.of_int n))
let log n = logs.(Int.min n 255)

let lmr_reduction remaining_depth move_index =
  let reduction =
    0.82 +. (log remaining_depth *. log move_index /. 2.4)
    |> Stdlib.int_of_float
    |> Int.max 1
    |> Int.min 8
  in
  Int.min (remaining_depth - 1) reduction
;;

let depth_after_reduction remaining_depth idx =
  let reduction =
    if remaining_depth >= lmr_depth_threshold && idx >= lmr_move_threshold
    then lmr_reduction remaining_depth idx
    else 0
  in
  Int.max 0 (remaining_depth - 1 - reduction)
;;

let history_lmr_divisor = 5400
let max_history_lmr_adjustment = 3

let history_lmr_adjustment history_score =
  Int.clamp_exn
    (history_score / history_lmr_divisor)
    ~min:(-max_history_lmr_adjustment)
    ~max:max_history_lmr_adjustment
;;

let late_move_reduction ~is_pv pos move ~history_score ~remaining_depth ~idx =
  let is_late_quiet =
    remaining_depth >= lmr_depth_threshold
    && idx >= lmr_move_threshold
    && (not (P.is_in_check pos))
    && not (P.is_capture pos move || T.is_promotion move)
  in
  if not is_late_quiet
  then 0
  else
    lmr_reduction remaining_depth idx
    - history_lmr_adjustment history_score
    - Bool.to_int is_pv
    |> Int.clamp_exn ~min:0 ~max:(remaining_depth - 1)
;;

let lmp_move_threshold = 4

(* TODO: Tune aspiration window size based on fail rate. *)
let aspiration_window = 120
let initial_alpha = -T.value_mate - 1
let initial_beta = T.value_mate + 1

let score_is_resolved_mate score completed_depth =
  let mate_distance = T.value_mate - Int.abs score in
  Int.abs score > T.value_mate_in_max_ply && mate_distance <= completed_depth
;;

module Stop = struct
  exception Out_of_time

  type t =
    { mutable deadline : float
    ; cancel : bool Atomic.t
    ; pondering : bool Atomic.t
    ; publish : unit -> unit
    ; mutable ticks : int
    }

  let unlimited () =
    { deadline = Float.infinity
    ; cancel = Atomic.make false
    ; pondering = Atomic.make false
    ; publish = ignore
    ; ticks = 0
    }
  ;;

  let tick t =
    t.ticks <- t.ticks + 1;
    if t.ticks land 2047 = 0
    then (
      t.publish ();
      if
        Atomic.get t.cancel
        || ((not (Atomic.get t.pondering)) && Float.(Unix.gettimeofday () >= t.deadline))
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
  ; probe_tables : bool
  ; pawn_table : Pawns.table
  ; nnue_stack : Nnue.stack option
  ; correction : Correction.t option
  ; mutable lmr_attempts : int
  ; mutable lmr_reruns : int
  ; search_fail_high_stage : int array
  ; search_fail_high_index : int array
  ; search_fail_high_depth : int array
  ; mutable stop : Stop.t
  }

let bishop_knight_attacker pos =
  let has_both colour =
    P.count_by_colour_and_pt pos colour T.BISHOP = 1
    && P.count_by_colour_and_pt pos colour T.KNIGHT = 1
  in
  if BB.popcount (P.pieces pos) <> 4
  then None
  else if has_both T.WHITE
  then Some T.WHITE
  else if has_both T.BLACK
  then Some T.BLACK
  else None
;;

let confinement_bonus ~bishop ~defender =
  let file = T.file_to_enum (T.file_of_sq defender) in
  let rank = T.rank_to_enum (T.rank_of_sq defender) in
  let matching_corner =
    if BB.contains P.dark_squares bishop
    then Int.abs (file + rank - 7)
    else Int.abs (file - rank)
  in
  let edge_distance = Int.min (Int.min file (7 - file)) (Int.min rank (7 - rank)) in
  (80 * matching_corner) + (48 * (3 - edge_distance))
;;

let bishop_knight_score pos attacker =
  let defender = P.square_of_pt_and_colour pos T.KING (T.other_colour attacker) in
  let bishop = P.square_of_pt_and_colour pos T.BISHOP attacker in
  let proximity pt =
    7 - BB.sq_distance defender (P.square_of_pt_and_colour pos pt attacker)
  in
  let score =
    T.bishop_value
    + T.knight_value
    + confinement_bonus ~bishop ~defender
    + (32 * proximity T.KING)
    + (12 * proximity T.KNIGHT)
  in
  if T.equal_colour attacker T.WHITE then score else -score
;;

let compute_static_eval stats ~ply pos =
  match bishop_knight_attacker pos, stats.nnue_stack with
  | Some attacker, _ -> bishop_knight_score pos attacker
  | None, Some stack -> Nnue.evaluate stack ply
  | None, None -> Eval.evaluate ~pawn_table:stats.pawn_table pos
;;

let static_eval ?(ply = 0) stats pos is_white =
  let score = P.static_eval pos ~compute:(compute_static_eval stats ~ply) in
  if is_white then score else -score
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

let mk_stats
      ?nnue_stack
      ?correction
      ?(stop = Stop.unlimited ())
      ?(probe_tables = true)
      ?(tbhits = 0)
      ()
  =
  { nodes = 0
  ; qnodes = 0
  ; seldepth = 0
  ; cutoffs = 0
  ; tt_probes = 0
  ; tt_hits = 0
  ; tbhits
  ; probe_tables
  ; pawn_table = Pawns.create ()
  ; nnue_stack
  ; correction
  ; lmr_attempts = 0
  ; lmr_reruns = 0
  ; search_fail_high_stage = Array.create ~len:Move_picker.stage_count 0
  ; search_fail_high_index = Array.create ~len:fail_high_index_bucket_count 0
  ; search_fail_high_depth = Array.create ~len:(T.max_ply + 1) 0
  ; stop
  }
;;

let valid_tt_move pos move =
  T.move_not_none move && P.pseudo_legal pos move && P.legal pos move
;;

let pv_from_tt (pos : P.t) tt max_len =
  (* TODO: Build PV from search return instead of TT. *)
  let rec loop pos acc remaining =
    if remaining <= 0 || P.rule50_count pos >= 100 || P.is_threefold_repetition pos
    then List.rev acc
    else (
      match TT.probe tt (P.key pos) with
      | None -> List.rev acc
      | Some entry when valid_tt_move pos entry.move ->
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
  Option.iter stats.nnue_stack ~f:(fun stack -> Nnue.enter stack ply pos);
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
      | _ when ply >= T.max_ply || check_depth <= 0 -> static_eval ~ply stats pos is_white
      | moves -> search_moves ~check_depth:(check_depth - 1) alpha moves)
    else if not (M.has_legal_non_check_move pos)
    then T.value_draw
    else if ply >= T.max_ply
    then static_eval ~ply stats pos is_white
    else (
      let stand_pat =
        Correction.apply stats.correction pos (static_eval ~ply stats pos is_white)
      in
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
;;

let value_from_tt value ply =
  if value > T.value_mate_in_max_ply
  then value - ply
  else if value < T.value_mated_in_max_ply
  then value + ply
  else value
;;

let tt_cutoff (entry : TT.entry) ~alpha ~beta ~ply =
  let value = value_from_tt entry.value ply in
  match entry.bound with
  | TT.BOUND_EXACT -> Some value
  | TT.BOUND_LOWER when value >= beta -> Some value
  | TT.BOUND_UPPER when value <= alpha -> Some value
  | _ -> None
;;

(* The search result is more reliable than the eval in tactical positions
   (e.g. a side that is only material down but getting mated). *)
let refine_eval eval_value (entry : TT.entry) ~ply =
  let value = value_from_tt entry.value ply in
  match entry.bound with
  | _ when entry.value = T.value_none -> eval_value
  | TT.BOUND_NONE -> eval_value
  | TT.BOUND_EXACT -> value
  | TT.BOUND_LOWER -> Int.max value eval_value
  | TT.BOUND_UPPER -> Int.min value eval_value
;;

let score_without_moves pos ply =
  if P.is_in_check pos then T.mated_in ply else T.value_draw
;;

let tablebase_score pos ply (wdl : Syzygy.wdl) =
  let has_move =
    if P.is_in_check pos
    then not (List.is_empty (Move_picker.qsearch_evasions pos))
    else M.has_legal_non_check_move pos
  in
  if not has_move
  then score_without_moves pos ply
  else (
    match wdl with
    | Loss -> -T.value_tb
    | Draw -> T.value_draw
    | Win -> T.value_tb)
;;

type node_progress =
  { alpha : int
  ; best_move : T.move option
  ; idx : int
  ; quiet_moves : T.move list
  ; captures : T.move list
  }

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
          ~previous
  =
  Option.iter stats.nnue_stack ~f:(fun stack -> Nnue.enter stack ply pos);
  stats.nodes <- stats.nodes + 1;
  if ply > stats.seldepth then stats.seldepth <- ply;
  Stop.tick stats.stop;
  let is_draw = P.is_draw pos ply in
  let at_ply_limit = ply >= T.max_ply || curr_ply >= T.max_ply in
  let wdl =
    if is_draw || at_ply_limit || not stats.probe_tables then None else Syzygy.probe pos
  in
  match wdl with
  | Some wdl ->
    stats.tbhits <- stats.tbhits + 1;
    tablebase_score pos ply wdl
  | None when is_draw -> T.value_draw
  | None when at_ply_limit -> static_eval ~ply stats pos is_white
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
      | None -> static_eval ~ply stats pos is_white
    in
    let is_in_check = P.is_in_check pos in
    let curr_ply =
      if is_in_check && ply < 2 * (max_depth + 1) then curr_ply - 1 else curr_ply
    in
    let remaining_depth = max_depth - curr_ply in
    (* All consumers of the static eval (NMP, RFP, TT eval slot) are gated on
       not being in check, so don't pay for an eval here when in check. *)
    let eval_value = if is_in_check then T.value_none else get_eval_value tt_entry in
    let corrected_eval =
      if is_in_check || remaining_depth <= 0
      then eval_value
      else Correction.apply stats.correction pos eval_value
    in
    let pruning_eval =
      match tt_entry with
      | Some entry when not is_in_check -> refine_eval corrected_eval entry ~ply
      | _ -> corrected_eval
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
              ~previous:(History.after_null_move previous)
        in
        if score >= beta then Some score else None)
      else None
    in
    let search_with_ply move alpha beta extra_ply ~is_null_window ~is_pv =
      TT.prefetch tt (P.prefetch_key pos move);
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
          ~previous:(History.after_move previous move (P.moved_piece_exn pos move))
    in
    let[@inline] search_late_move move ~history_score ~idx ~alpha ~beta =
      let search_null_window extra_ply =
        search_with_ply move alpha (alpha + 1) extra_ply ~is_null_window:true ~is_pv:false
      in
      let reduction =
        late_move_reduction ~is_pv pos move ~history_score ~remaining_depth ~idx
      in
      let score =
        if reduction = 0
        then search_null_window 0
        else (
          stats.lmr_attempts <- stats.lmr_attempts + 1;
          let reduced_score = search_null_window reduction in
          if reduced_score > alpha
          then (
            stats.lmr_reruns <- stats.lmr_reruns + 1;
            search_null_window 0)
          else reduced_score)
      in
      if score > alpha && beta - alpha > 1
      then search_with_ply move alpha beta 0 ~is_null_window:false ~is_pv:false
      else score
    in
    (* Skip very late quiet moves in shallow non-PV null-window nodes
       because they are unlikely to raise alpha. *)
    let may_skip_late_quiets =
      is_null_window && (not is_pv) && (not is_in_check) && remaining_depth = 2
    in
    let may_skip_losing_moves =
      (not is_in_check)
      && remaining_depth <= see_pruning_max_depth
      && has_non_pawn_material
    in
    let loses_material stage move ~is_quiet =
      (match stage with
       | Move_picker.Killers | Quiets | Bad_captures -> true
       | Hash | Evasions | Good_captures -> false)
      && (not (P.see_ge pos move (see_threshold ~is_quiet remaining_depth)))
      && not
           (P.gives_check pos move
            && P.see_ge pos move (see_check_threshold remaining_depth))
    in
    let can_prune_by_eval { alpha; idx; _ } =
      idx > 0 && alpha > T.value_tb_loss_in_max_ply
    in
    let may_skip_futile_quiets =
      (not is_pv) && (not is_in_check) && remaining_depth <= futility_max_depth
    in
    let is_futile_quiet ({ alpha; idx; _ } as progress) =
      let reduced_depth = depth_after_reduction remaining_depth idx in
      let may_be_futile =
        may_skip_futile_quiets
        && can_prune_by_eval progress
        && reduced_depth <= futility_max_reduced_depth
      in
      fun move ~history_score ->
        may_be_futile
        && corrected_eval + futility_margin reduced_depth history_score <= alpha
        && (not (T.is_promotion move))
        && not (P.gives_check pos move)
    in
    let store_in_tt move value bound =
      (match stats.correction with
       | Some table
         when (not is_in_check)
              && (T.move_is_none move
                  || not (P.is_capture pos move || T.is_promotion move)) ->
         Correction.update
           table
           pos
           ~depth:remaining_depth
           ~raw:eval_value
           ~score:value
           ~bound
       | _ -> ());
      TT.store
        tt
        ~key:(P.key pos)
        ~m:move
        ~depth:remaining_depth
        ~eval_value
        ~value:(value_to_tt value ply)
        ~bound
    in
    let update_cutoff_history { quiet_moves; captures; _ } move ~is_quiet =
      let adjust_quiet adjust move =
        adjust history_tbl ~previous move remaining_depth (P.moved_piece_exn pos move)
      in
      let adjust_capture adjust move =
        adjust
          history_tbl
          move
          remaining_depth
          (P.moved_piece_exn pos move)
          ~victim:(P.piece_on pos (T.move_dst move))
      in
      if T.move_is_ok move
      then (
        if is_quiet
        then (
          if not (T.equal_move_type (T.get_move_type move) T.CASTLING)
          then K.add_killer killers ply move;
          adjust_quiet History.update move;
          List.iter quiet_moves ~f:(adjust_quiet History.penalize))
        else adjust_capture History.update_capture move);
      List.iter captures ~f:(adjust_capture History.penalize_capture)
    in
    let do_move
          ({ alpha; best_move; idx; quiet_moves; captures } as progress)
          stage
          move
          ~history_score
      =
      let is_quiet = not (P.is_capture pos move || T.is_promotion move) in
      let can_skip =
        (is_quiet
         && ((may_skip_late_quiets && idx >= lmp_move_threshold)
             || is_futile_quiet progress move ~history_score))
        || (may_skip_losing_moves
            && can_prune_by_eval progress
            && loses_material stage move ~is_quiet)
      in
      if can_skip
      then Continue_or_stop.Continue { progress with idx = idx + 1 }
      else (
        let score =
          if idx = 0
          then search_with_ply move alpha beta 0 ~is_null_window:false ~is_pv
          else search_late_move move ~history_score ~idx ~alpha ~beta
        in
        if score >= beta
        then (
          stats.cutoffs <- stats.cutoffs + 1;
          record_search_fail_high stats stage idx remaining_depth;
          update_cutoff_history progress move ~is_quiet;
          store_in_tt move score TT.BOUND_LOWER;
          Continue_or_stop.Stop beta)
        else
          Continue_or_stop.Continue
            { alpha = Int.max alpha score
            ; best_move = (if score > alpha then Some move else best_move)
            ; idx = idx + 1
            ; quiet_moves = (if is_quiet then move :: quiet_moves else quiet_moves)
            ; captures = (if is_quiet then captures else move :: captures)
            })
    in
    if Option.is_some tt_entry then stats.tt_hits <- stats.tt_hits + 1;
    (* No TT cutoffs at PV nodes: a truncated PV node returns a score the
       parent treats as exact while the line below it is lost.
       The TT cutoff applies at every depth: entries are stored with depth >= 1,
       so a hit always satisfies the depth condition of a qsearch-bound node. *)
    let cutoff =
      match tt_entry with
      | Some entry when (not is_pv) && entry.depth >= remaining_depth ->
        tt_cutoff entry ~alpha ~beta ~ply
      | _ -> None
    in
    match cutoff with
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
              if valid_tt_move pos entry.move then Some entry.move else None)
          in
          let finish { alpha = score; best_move; idx = count; _ } =
            if count = 0
            then score_without_moves pos ply
            else (
              (match best_move with
               | Some move when not is_null_window ->
                 store_in_tt move score TT.BOUND_EXACT
               | Some _ -> ()
               | None -> store_in_tt T.none_move score TT.BOUND_UPPER);
              score)
          in
          Move_picker.fold_until
            pos
            ~history_tbl
            ~previous
            ~hash_move
            ~killer_moves:(K.get_killers killers ply)
            ~init:{ alpha; best_move = None; idx = 0; quiet_moves = []; captures = [] }
            ~should_drop_quiet:is_futile_quiet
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

let total_counts stats helper_progress =
  Array.fold helper_progress ~init:(counts stats) ~f:(fun a progress ->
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
  { root : P.t
  ; network : Nnue.t option
  ; root_moves : T.move list
  ; root_tbhits : int
  ; probe_tables : bool
  ; max_depth : int
  ; tt : TT.t
  ; start : float
  ; cpu_start : float
  ; soft_s : float
  ; deadline : float
  ; cancel : bool Atomic.t
  ; pondering : bool Atomic.t
  ; helper_progress : counts Atomic.t array
  }

type role =
  | Main of (info -> unit)
  | Helper of counts Atomic.t

type worker =
  { search : search
  ; role : role
  ; stats : stats
  ; killers : K.t
  ; history_tbl : History.t
  ; mutable aspiration_retries : int
  ; mutable aspiration_nodes : int
  }

type root_result =
  { best_move : T.move
  ; best_score : int
  ; best_effort : float
  ; move_scores : (T.move * int) list
  }

let search_root worker ~depth ~alpha ~beta moves =
  let { search; stats; killers; history_tbl; _ } = worker in
  let root_history = History.get history_tbl ~previous:History.no_previous_move in
  let search_move ?(reduction = 0) move ~alpha ~beta ~is_pv =
    -pv_search
       (P.do_move' search.root move)
       reduction
       (depth - 1)
       (-beta)
       (-alpha)
       (not (P.is_white_to_move search.root))
       root_search_ply
       ~stats
       ~tt:search.tt
       ~killers
       ~is_null_window:(not is_pv)
       ~history_tbl
       ~previous:
         (History.after_move
            History.no_previous_move
            move
            (P.moved_piece_exn search.root move))
       ~is_pv
  in
  let nodes () = stats.nodes + stats.qnodes in
  let start_nodes = nodes () in
  let first_move = List.hd_exn moves in
  let first_score = search_move first_move ~alpha ~beta ~is_pv:true in
  let first_nodes = nodes () - start_nodes in
  let rec search_remaining idx best_move best_score best_nodes scored = function
    | [] ->
      let total_nodes = Int.max 1 (nodes () - start_nodes) in
      { best_move
      ; best_score
      ; best_effort = Float.of_int best_nodes /. Float.of_int total_nodes
      ; move_scores = List.rev scored
      }
    | move :: rest ->
      let alpha = best_score in
      let move_start = nodes () in
      let reduction =
        if alpha > T.value_mate_in_max_ply
        then 0
        else
          late_move_reduction
            ~is_pv:true
            search.root
            move
            ~history_score:(root_history move (P.moved_piece_exn search.root move))
            ~remaining_depth:depth
            ~idx
      in
      let probe = search_move ~reduction move ~alpha ~beta:(alpha + 1) ~is_pv:false in
      let probe =
        if reduction > 0 && probe > alpha
        then search_move move ~alpha ~beta:(alpha + 1) ~is_pv:false
        else probe
      in
      let score =
        (* Fail-hard probes can return alpha for a worse move. Only a strict
           improvement warrants a wider search. *)
        if probe > alpha && beta - alpha > 1
        then search_move move ~alpha ~beta ~is_pv:true
        else probe
      in
      let scored = (move, score) :: scored in
      if score > best_score
      then search_remaining (idx + 1) move score (nodes () - move_start) scored rest
      else search_remaining (idx + 1) best_move best_score best_nodes scored rest
  in
  search_remaining
    1
    first_move
    first_score
    first_nodes
    [ first_move, first_score ]
    (List.tl_exn moves)
;;

let search_depth worker ~depth ~previous_score moves =
  let attempt ~alpha ~beta =
    (match worker.role with
     | Main _ -> TT.new_search worker.search.tt
     | Helper _ -> ());
    search_root worker ~depth ~alpha ~beta moves
  in
  let full_window () = attempt ~alpha:initial_alpha ~beta:initial_beta in
  match previous_score with
  | None -> full_window ()
  | Some score ->
    let alpha = score - aspiration_window in
    let beta = score + aspiration_window in
    let nodes () = worker.stats.nodes + worker.stats.qnodes in
    let before = nodes () in
    let result = attempt ~alpha ~beta in
    if alpha < result.best_score && result.best_score < beta
    then result
    else (
      worker.aspiration_retries <- worker.aspiration_retries + 1;
      worker.aspiration_nodes <- worker.aspiration_nodes + (nodes () - before);
      full_window ())
;;

let publish_progress worker =
  match worker.role with
  | Main _ -> ()
  | Helper progress -> Atomic.set progress (counts worker.stats)
;;

let report_depth worker ~depth { best_move; best_score; _ } =
  match worker.role with
  | Helper _ -> publish_progress worker
  | Main on_info ->
    let { search; stats; _ } = worker in
    let total = total_counts stats search.helper_progress in
    let elapsed =
      Float.max
        0.000001
        (if Array.is_empty search.helper_progress
         then Stdlib.Sys.time () -. search.cpu_start
         else Unix.gettimeofday () -. search.start)
    in
    let nodes = total.main + total.quiescence in
    let nps = Int.of_float (Float.of_int nodes /. elapsed) in
    let tthit = if total.probes = 0 then 0 else total.hits * 100 / total.probes in
    let cut = if nodes = 0 then 0 else total.cuts * 100 / nodes in
    let pv =
      best_move :: pv_from_tt (P.do_move' search.root best_move) search.tt (depth - 1)
    in
    on_info
      { depth
      ; pv
      ; score = best_score
      ; nodes
      ; main_nodes = total.main
      ; qnodes = total.quiescence
      ; seldepth = stats.seldepth
      ; elapsed
      ; nps
      ; aspiration_retries = worker.aspiration_retries
      ; aspiration_nodes = worker.aspiration_nodes
      ; tthit
      ; tbhits = total.tb
      ; cut
      ; lmr = stats.lmr_attempts
      ; lmr_re = stats.lmr_reruns
      ; fh_stage = Array.copy stats.search_fail_high_stage
      ; fh_index = Array.copy stats.search_fail_high_index
      ; fh_depth = Array.copy stats.search_fail_high_depth
      }
;;

let soft_limit_factor search ~depth ~stability ~previous_scores result =
  match List.nth previous_scores 2 with
  | Some earlier_score
    when depth >= 5 && Float.(search.start +. search.soft_s < search.deadline) ->
    Time_control.soft_scale
      ~stability
      ~score_drop:(earlier_score - result.best_score)
      ~best_effort:result.best_effort
  | _ -> 1.
;;

let soft_limit_reached worker ~factor =
  match worker.role with
  | Helper _ -> false
  | Main _ ->
    (* The next depth costs about as much as all earlier depths combined. *)
    let { start; soft_s; _ } = worker.search in
    Float.(2. *. (Unix.gettimeofday () -. start) >= factor *. soft_s)
;;

let should_stop worker ~depth ~score =
  depth >= worker.search.max_depth
  || score_is_resolved_mate score depth
  || Atomic.get worker.search.cancel
;;

let order_root_moves move_scores =
  List.stable_sort move_scores ~compare:(fun (_, a) (_, b) -> compare b a)
  |> List.map ~f:fst
;;

let run_worker search ~history_tbl role =
  let nnue_stack =
    Option.map search.network ~f:(fun network -> Nnue.create network search.root)
  in
  let correction = Option.map nnue_stack ~f:(fun _ -> History.correction history_tbl) in
  let worker =
    { search
    ; role
    ; stats =
        mk_stats
          ?nnue_stack
          ?correction
          ~probe_tables:search.probe_tables
          ~tbhits:
            (match role with
             | Main _ -> search.root_tbhits
             | Helper _ -> 0)
          ()
    ; killers = K.mk ()
    ; history_tbl
    ; aspiration_retries = 0
    ; aspiration_nodes = 0
    }
  in
  let stop =
    { Stop.deadline = search.deadline
    ; cancel = search.cancel
    ; pondering = search.pondering
    ; publish = (fun () -> publish_progress worker)
    ; ticks = 0
    }
  in
  let best_so_far = ref (List.hd_exn search.root_moves) in
  let rec iterative_deepening ~depth ~stability ~previous_scores moves =
    (* Always finish depth one so an interruption has a move to return. *)
    if depth = 2 then worker.stats.stop <- stop;
    let previous_score = List.hd previous_scores in
    let result = search_depth worker ~depth ~previous_score moves in
    report_depth worker ~depth result;
    let stability =
      if depth > 1 && T.equal_move result.best_move !best_so_far then stability + 1 else 0
    in
    best_so_far := result.best_move;
    let soft_factor =
      soft_limit_factor search ~depth ~stability ~previous_scores result
    in
    let pondering = Atomic.get search.pondering in
    let out_of_time = soft_limit_reached worker ~factor:soft_factor in
    if
      should_stop worker ~depth ~score:result.best_score
      || (out_of_time && not pondering)
    then result.best_move
    else (
      if out_of_time then stop.deadline <- Float.neg_infinity;
      iterative_deepening
        ~depth:(depth + 1)
        ~stability
        ~previous_scores:(result.best_score :: previous_scores)
        (order_root_moves result.move_scores))
  in
  match
    iterative_deepening ~depth:1 ~stability:0 ~previous_scores:[] search.root_moves
  with
  | move -> move
  | exception Stop.Out_of_time -> !best_so_far
;;

let fresh_histories pool =
  let correction = Correction.create () in
  Array.init (Search_pool.size pool) ~f:(fun _ -> History.mk ~correction ())
;;

let get_best_move
      ?network
      ?(pool = Search_pool.single)
      ?(cancel = Atomic.make false)
      ?(pondering = Atomic.make false)
      ?(on_info : info -> unit = ignore)
      ?(budget : Time_control.budget option)
      ?(tt = TT.mk ())
      ?(histories = fresh_histories pool)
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
    let root_moves, root_tbhits, probe_tables =
      match Syzygy.best_root_moves pos moves with
      | Some best -> best, List.length moves, false
      | None -> moves, 0, true
    in
    let size = Search_pool.size pool in
    let helper_progress =
      Array.init (size - 1) ~f:(fun _ ->
        Atomic.make { main = 0; quiescence = 0; probes = 0; hits = 0; tb = 0; cuts = 0 })
    in
    let search =
      { root = pos
      ; network
      ; root_moves
      ; root_tbhits
      ; probe_tables
      ; max_depth
      ; tt
      ; start
      ; cpu_start
      ; soft_s
      ; deadline
      ; cancel
      ; pondering
      ; helper_progress
      }
    in
    let run_helper id =
      match
        run_worker search ~history_tbl:histories.(id) (Helper helper_progress.(id - 1))
      with
      | _ -> ()
      | exception exn ->
        Atomic.set cancel true;
        raise exn
    in
    let run_main () =
      Exn.protect
        ~f:(fun () -> run_worker search ~history_tbl:histories.(0) (Main on_info))
        ~finally:(fun () -> Atomic.set cancel true)
    in
    Search_pool.run pool ~helper:run_helper ~main:run_main)
;;
