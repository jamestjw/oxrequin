open Base
module BB = Bitboard.Bitboard
module P = Position.Position
module M = Movegen.MoveGen
module T = Types.Types
module K = Killer
module TT = Transposition_table
module Eval = Evaluation

let null_move_reduction = 3
let qsearch_max_depth = 12
let qsearch_check_depth = 1
let qsearch_delta_margin = T.queen_value + T.pawn_value
let qsearch_see_threshold = T.pawn_value
let lmr_depth_threshold = 3
let lmr_move_threshold = 3
let root_search_ply = 1

let reverse_futility_margin = function
  | 1 -> T.bishop_value
  | 2 -> T.rook_value + T.knight_value
  | depth -> 300 * depth
;;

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
let generate_moves pos = M.generate_legal pos

let has_legal_non_check_move pos =
  assert (not (P.is_in_check pos));
  let us = P.side_to_move pos in
  (* Most non-check nodes have a legal pawn push. Proving that cheaply avoids
     allocating a full move list merely to rule out stalemate. *)
  let unpinned_pawns =
    BB.bb_and
      (P.pieces_of_colour_and_pt pos us T.PAWN)
      (BB.bb_not (P.blockers_for_king pos us))
  in
  let pawn_pushes =
    BB.bb_and
      (BB.shift unpinned_pawns (T.pawn_push_direction us))
      (BB.bb_not (P.pieces pos))
  in
  BB.bb_not_zero pawn_pushes
  ||
  (* King mobility is a useful fast path in pawnless endgames. *)
  let king_sq = P.square_of_pt_and_colour pos T.KING us in
  let king_targets =
    BB.bb_and (BB.attacks_bb T.KING king_sq) (BB.bb_not (P.pieces_of_colour pos us))
  in
  BB.fold_sq king_targets ~init:false ~f:(fun found dst ->
    found || P.legal pos (T.mk_move dst king_sq))
  || not (List.is_empty (generate_moves pos))
;;

let static_eval pos is_white =
  let offset = if is_white then 1 else -1 in
  offset * P.static_eval pos ~compute:Eval.evaluate
;;

let score_is_resolved_mate score completed_depth =
  let mate_distance = T.value_mate - Int.abs score in
  Int.abs score > T.value_mate_in_max_ply && mate_distance <= completed_depth
;;

let capture_order_score pos move =
  let victim_value =
    match P.piece_on pos (T.move_dst move) with
    | Some piece -> T.piece_value piece
    | None -> 0
  in
  let attacker_value = P.piece_on_exn pos (T.move_src move) |> T.piece_value in
  let promotion_bonus = if T.is_promotion move then T.queen_value else 0 in
  (victim_value * 16) - attacker_value + promotion_bonus
;;

let ordered_moves_by_score moves ~score =
  List.map moves ~f:(fun move -> move, score move)
  |> List.sort ~compare:(fun (_, s1) (_, s2) -> Int.compare s2 s1)
  |> List.map ~f:fst
;;

type stats =
  { mutable nodes : int
  ; mutable qnodes : int
  ; mutable cutoffs : int
  ; mutable tt_probes : int
  ; mutable tt_hits : int
  ; mutable lmr_attempts : int
  ; mutable lmr_reruns : int
  ; search_fail_high_stage : int array
  ; search_fail_high_index : int array
  ; search_fail_high_depth : int array
  }

type info =
  { depth : int
  ; score : int
    (* Cumulative work for this search, including failed aspiration attempts.
     [nodes] counts both main-search and quiescence function entries. *)
  ; nodes : int
  ; main_nodes : int
  ; qnodes : int
  ; elapsed : float (* CPU seconds since search entry, including setup. *)
  ; nps : int
  ; aspiration_retries : int
  ; aspiration_nodes : int
  ; tthit : int
  ; cut : int
  ; lmr : int
  ; lmr_re : int
  ; fh_stage : int array
  ; fh_index : int array
  ; fh_depth : int array
  }

type pv_info =
  { depth : int
  ; pv : T.move list
  }

type instrumentation =
  { on_info : info -> unit
  ; on_pv : pv_info -> unit
  }

type move_stage =
  | Stage_hash
  | Stage_evasions
  | Stage_good_captures
  | Stage_killers
  | Stage_quiets
  | Stage_bad_captures
  | Stage_done

type move_picker =
  { pos : P.t
  ; in_check : bool
  ; history_tbl : History.t
  ; hash_move : T.move option
  ; killer_moves : T.move list
  ; mutable stage : move_stage
  ; mutable evasions : T.move list option
  ; mutable good_captures : T.move list option
  ; mutable quiets : T.move list option
  ; mutable bad_captures : T.move list option
  ; mutable current_stage : move_stage
  ; mutable stage_moves : T.move list
  }

let searchable_stage_count = 6

let move_stage_to_index = function
  | Stage_hash -> 0
  | Stage_evasions -> 1
  | Stage_good_captures -> 2
  | Stage_killers -> 3
  | Stage_quiets -> 4
  | Stage_bad_captures -> 5
  | Stage_done -> invalid_arg "Stage_done has no fail-high bucket"
;;

let move_stage_name = function
  | Stage_hash -> "hash"
  | Stage_evasions -> "evasions"
  | Stage_good_captures -> "good_caps"
  | Stage_killers -> "killers"
  | Stage_quiets -> "quiets"
  | Stage_bad_captures -> "bad_caps"
  | Stage_done -> "done"
;;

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
  stats.search_fail_high_stage.(move_stage_to_index stage)
  <- stats.search_fail_high_stage.(move_stage_to_index stage) + 1;
  let index_bucket = fail_high_index_bucket idx in
  stats.search_fail_high_index.(index_bucket)
  <- stats.search_fail_high_index.(index_bucket) + 1;
  let depth_bucket = Int.min remaining_depth T.max_ply in
  stats.search_fail_high_depth.(depth_bucket)
  <- stats.search_fail_high_depth.(depth_bucket) + 1
;;

let mk_stats () =
  { nodes = 0
  ; qnodes = 0
  ; cutoffs = 0
  ; tt_probes = 0
  ; tt_hits = 0
  ; lmr_attempts = 0
  ; lmr_reruns = 0
  ; search_fail_high_stage = Array.create ~len:searchable_stage_count 0
  ; search_fail_high_index = Array.create ~len:fail_high_index_bucket_count 0
  ; search_fail_high_depth = Array.create ~len:(T.max_ply + 1) 0
  }
;;

let default_instrumentation =
  { on_info = (fun (_ : info) -> ()); on_pv = (fun (_ : pv_info) -> ()) }
;;

let killer_is_usable pos hash_move move =
  T.move_is_ok move
  && (not (Option.value_map hash_move ~default:false ~f:(T.equal_move move)))
  && (not (P.is_capture pos move))
  && (not (T.is_promotion move))
  && P.pseudo_legal pos move
  && P.legal pos move
;;

let is_legal_generated_move pos =
  let us = P.side_to_move pos in
  let pinned = P.blockers_for_king pos us |> BB.bb_and @@ P.pieces_of_colour pos us in
  let king_sq = P.square_of_pt_and_colour pos T.KING us in
  fun move ->
    let src_sq = T.move_src move in
    not
    @@ (((BB.bb_not_zero @@ BB.sq_and_bb src_sq pinned)
         || T.equal_square src_sq king_sq
         || T.equal_move_type (T.get_move_type move) T.EN_PASSANT)
        && not (P.legal pos move))
;;

let generated_capture_moves pos =
  let is_legal = is_legal_generated_move pos in
  assert (not (BB.bb_not_zero @@ P.checkers pos));
  M.generate M.CAPTURES pos |> List.filter ~f:is_legal
;;

let generated_quiet_moves pos =
  generate_moves pos |> List.filter ~f:(fun move -> not (P.is_capture pos move))
;;

let get_evasions picker =
  match picker.evasions with
  | Some moves -> moves
  | None ->
    let moves =
      generate_moves picker.pos
      |> List.filter ~f:(fun move ->
        not (Option.value_map picker.hash_move ~default:false ~f:(T.equal_move move)))
      |> ordered_moves_by_score ~score:(fun move ->
        if P.is_capture picker.pos move
        then
          if T.is_promotion move || P.see_ge picker.pos move 1
          then 2000000 + capture_order_score picker.pos move
          else -2000000 + capture_order_score picker.pos move
        else History.get picker.history_tbl move (P.moved_piece_exn picker.pos move))
    in
    picker.evasions <- Some moves;
    moves
;;

let populate_capture_buckets picker =
  match picker.good_captures, picker.bad_captures with
  | Some _, Some _ -> ()
  | _ ->
    let good_captures, bad_captures =
      generated_capture_moves picker.pos
      |> List.filter ~f:(fun move ->
        not (Option.value_map picker.hash_move ~default:false ~f:(T.equal_move move)))
      |> List.fold ~init:([], []) ~f:(fun (good_acc, bad_acc) move ->
        if T.is_promotion move || P.see_ge picker.pos move 1
        then move :: good_acc, bad_acc
        else good_acc, move :: bad_acc)
    in
    picker.good_captures
    <- Some (ordered_moves_by_score good_captures ~score:(capture_order_score picker.pos));
    picker.bad_captures
    <- Some
         (ordered_moves_by_score bad_captures ~score:(fun move ->
            -2000000 + capture_order_score picker.pos move))
;;

let get_good_captures picker =
  populate_capture_buckets picker;
  Option.value_exn picker.good_captures
;;

let get_quiets picker =
  match picker.quiets with
  | Some moves -> moves
  | None ->
    let moves =
      generated_quiet_moves picker.pos
      |> List.filter ~f:(fun move ->
        (not (List.exists picker.killer_moves ~f:(T.equal_move move)))
        && not (Option.value_map picker.hash_move ~default:false ~f:(T.equal_move move)))
      |> ordered_moves_by_score ~score:(fun move ->
        History.get picker.history_tbl move (P.moved_piece_exn picker.pos move))
    in
    picker.quiets <- Some moves;
    moves
;;

let get_bad_captures picker =
  populate_capture_buckets picker;
  Option.value_exn picker.bad_captures
;;

let refill_move_picker picker =
  match picker.stage with
  | Stage_hash ->
    picker.stage <- (if picker.in_check then Stage_evasions else Stage_good_captures);
    picker.current_stage <- Stage_hash;
    picker.stage_moves <- Option.to_list picker.hash_move
  | Stage_evasions ->
    picker.stage <- Stage_done;
    picker.current_stage <- Stage_evasions;
    picker.stage_moves <- get_evasions picker
  | Stage_good_captures ->
    picker.stage <- Stage_killers;
    picker.current_stage <- Stage_good_captures;
    picker.stage_moves <- get_good_captures picker
  | Stage_killers ->
    picker.stage <- Stage_quiets;
    picker.current_stage <- Stage_killers;
    picker.stage_moves
    <- List.filter picker.killer_moves ~f:(killer_is_usable picker.pos picker.hash_move)
  | Stage_quiets ->
    picker.stage <- Stage_bad_captures;
    picker.current_stage <- Stage_quiets;
    picker.stage_moves <- get_quiets picker
  | Stage_bad_captures ->
    picker.stage <- Stage_done;
    picker.current_stage <- Stage_bad_captures;
    picker.stage_moves <- get_bad_captures picker
  | Stage_done ->
    picker.current_stage <- Stage_done;
    picker.stage_moves <- []
;;

let rec next_move picker =
  match picker.stage_moves with
  | move :: rest ->
    picker.stage_moves <- rest;
    Some (picker.current_stage, move)
  | [] ->
    if Poly.(picker.stage = Stage_done)
    then None
    else (
      refill_move_picker picker;
      next_move picker)
;;

let mk_move_picker pos ~history_tbl ~hash_move ~killer_moves =
  { pos
  ; in_check = P.is_in_check pos
  ; history_tbl
  ; hash_move
  ; killer_moves
  ; stage = Stage_hash
  ; evasions = None
  ; good_captures = None
  ; quiets = None
  ; bad_captures = None
  ; current_stage = Stage_done
  ; stage_moves = []
  }
;;

let pv_from_tt (pos : P.t) tt max_len =
  (* TODO: Build PV from search return instead of TT. *)
  let rec loop pos acc remaining =
    if remaining <= 0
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

let rec qsearch pos alpha beta is_white ply ~(stats : stats) ~qdepth ~check_depth =
  stats.qnodes <- stats.qnodes + 1;
  (* The in-check branch below recurses through quiet evasions, so repetition
     and 50-move draws are reachable inside qsearch and must be scored. *)
  if P.is_draw pos ply
  then T.value_draw
  else (
    let in_check = P.is_in_check pos in
    (* Terminal positions take precedence over search budgets and stand pat:
       neither a static eval nor a window bound is valid for mate/stalemate. *)
    let evasions = if in_check then generate_moves pos else [] in
    let has_legal_move =
      if in_check then not (List.is_empty evasions) else has_legal_non_check_move pos
    in
    if not has_legal_move
    then if in_check then -(T.value_mate - ply) else T.value_draw
    else if qdepth <= 0 || (in_check && check_depth <= 0)
    then if in_check then static_eval pos is_white else alpha
    else if in_check
    then (
      (* In-check path: don't compute stand_pat — none of the branches below use
       it when in_check, so the eval call would be wasted. *)
      let sorted_moves =
        ordered_moves_by_score evasions ~score:(fun m ->
          2000000 + capture_order_score pos m)
      in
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
               ~qdepth:(qdepth - 1)
               ~check_depth:(check_depth - 1)
          in
          if score >= beta
          then (
            stats.cutoffs <- stats.cutoffs + 1;
            beta)
          else loop (Int.max alpha score) rest
      in
      loop alpha sorted_moves)
    else (
      let stand_pat = static_eval pos is_white in
      let alpha = if stand_pat > alpha then stand_pat else alpha in
      if stand_pat >= beta
      then beta
      else if stand_pat + qsearch_delta_margin <= alpha
      then alpha
      else (
        let captures =
          generated_capture_moves pos
          |> List.filter ~f:(fun move ->
            match T.get_ppt move with
            | Some T.QUEEN -> true
            | Some _ -> false
            | None -> P.see_ge pos move qsearch_see_threshold)
        in
        (* Quiet checks at the first qsearch ply only: a null-move search that
           lands directly in qsearch is otherwise blind to mating threats
           delivered by quiet moves, so the side to move can stand pat its way
           past a forced mate (zugzwang-style positions). *)
        let quiet_checks =
          if qdepth = qsearch_max_depth
          then
            M.generate M.QUIET_CHECKS pos |> List.filter ~f:(is_legal_generated_move pos)
          else []
        in
        let moves =
          captures @ quiet_checks
          |> List.filter ~f:(fun move ->
            let move_gain =
              match P.piece_on pos (T.move_dst move) with
              | Some p -> T.piece_value p
              | None ->
                (match T.get_ppt move with
                 | Some ppt -> T.piece_type_value ppt
                 | None -> 0)
            in
            stand_pat + move_gain + qsearch_delta_margin > alpha)
        in
        if List.is_empty moves
        then alpha
        else (
          let sorted_moves =
            ordered_moves_by_score moves ~score:(fun m ->
              2000000 + capture_order_score pos m)
          in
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
                   ~qdepth:(qdepth - 1)
                   ~check_depth:qsearch_check_depth
              in
              if score >= beta
              then (
                stats.cutoffs <- stats.cutoffs + 1;
                beta)
              else loop (Int.max alpha score) rest
          in
          loop alpha sorted_moves))))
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
          ~may_prune
          ~tt
          ~killers
          ~is_null_window
          ~is_pv
          ~history_tbl
  =
  stats.nodes <- stats.nodes + 1;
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
  let remaining_depth = max_depth - curr_ply in
  if P.is_draw pos ply
  then T.value_draw
  else if curr_ply >= T.max_ply
  then static_eval pos is_white
  else (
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
      | None -> static_eval pos is_white
    in
    let is_in_check = P.is_in_check pos in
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
    let maybe_attempt_nmp pos =
      let stm = P.side_to_move pos in
      let has_non_pawn_material = P.non_pawn_material_for_colour pos stm > 0 in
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
              ~may_prune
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
          ~may_prune:(not @@ P.is_capture pos move)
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
        && may_prune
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
              may_prune
              && (not is_pv)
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
          ignore
          @@ TT.store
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
    (* Try to get an early-exit score from the TT entry. The hash move itself
       is searched by the move picker (Stage_hash), which is the single path
       responsible for searching ordered moves. *)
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
          ~qdepth:qsearch_max_depth
          ~check_depth:qsearch_check_depth
      else if
        (not is_in_check)
        && (not is_pv)
        && remaining_depth <= 3
        && may_prune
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
          let move_picker =
            mk_move_picker
              pos
              ~history_tbl
              ~hash_move
              ~killer_moves:(K.get_killers killers ply)
          in
          (match next_move move_picker with
           | None ->
             (* Either draw or mate *)
             if P.is_in_check pos then -(T.value_mate - ply) else T.value_draw
           | Some (first_stage, first_move) ->
             let rec loop_moves acc stage move =
               match do_move acc stage move with
               | Continue_or_stop.Stop score -> score, None, true
               | Continue_or_stop.Continue ((score, best_move, _, _) as next_acc) ->
                 (match next_move move_picker with
                  | None -> score, best_move, false
                  | Some (stage, move) -> loop_moves next_acc stage move)
             in
             let score, best_move, is_cut =
               loop_moves (alpha, None, 0, []) first_stage first_move
             in
             if not is_cut
             then (
               match best_move, is_null_window with
               | Some m, false ->
                 ignore
                 @@ TT.store
                      tt
                      ~key:(P.key pos)
                      ~m
                      ~depth:remaining_depth
                      ~eval_value
                      ~value:(value_to_tt score ply)
                      ~bound:TT.BOUND_EXACT
               | None, _ ->
                 (* It's fine to set an upper bound even if we are doing a null move search *)
                 ignore
                 @@ TT.store
                      tt
                      ~key:(P.key pos)
                      ~m:T.none_move
                      ~depth:remaining_depth
                      ~eval_value
                      ~value:(value_to_tt score ply)
                      ~bound:TT.BOUND_UPPER
               | _ -> ());
             score)))
;;

let get_best_move ?(instrumentation = default_instrumentation) (pos : P.t) max_depth
  : T.move
  =
  let start_time = Stdlib.Sys.time () in
  let stats = mk_stats () in
  let nodes () = stats.nodes + stats.qnodes in
  let aspiration_retries = ref 0 in
  let aspiration_nodes = ref 0 in
  let rec iterative_deepening curr_depth moves tt killers history_tbl prev_score =
    if curr_depth < max_depth
    then (
      let tt = TT.new_search tt in
      History.decay history_tbl;
      let alpha, beta =
        match prev_score with
        | None -> initial_alpha, initial_beta
        | Some score ->
          let a = score - aspiration_window in
          let b = score + aspiration_window in
          a, b
      in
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
           ~may_prune:(not @@ P.is_capture pos move)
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
        iterative_deepening curr_depth moves tt killers history_tbl None)
      else (
        let elapsed = Float.max 0.000001 (Stdlib.Sys.time () -. start_time) in
        let total_nodes = nodes () in
        let nps = Int.of_float (Float.of_int total_nodes /. elapsed) in
        let tthit =
          if stats.tt_probes = 0 then 0 else stats.tt_hits * 100 / stats.tt_probes
        in
        let cut = if total_nodes = 0 then 0 else stats.cutoffs * 100 / total_nodes in
        instrumentation.on_info
          { depth = curr_depth + 1
          ; score = best_score
          ; nodes = total_nodes
          ; main_nodes = stats.nodes
          ; qnodes = stats.qnodes
          ; elapsed
          ; nps
          ; aspiration_retries = !aspiration_retries
          ; aspiration_nodes = !aspiration_nodes
          ; tthit
          ; cut
          ; lmr = stats.lmr_attempts
          ; lmr_re = stats.lmr_reruns
          ; fh_stage = Array.copy stats.search_fail_high_stage
          ; fh_index = Array.copy stats.search_fail_high_index
          ; fh_depth = Array.copy stats.search_fail_high_depth
          };
        (* Seed PV with the root best move since TT entries at the root can be
           missing (e.g., upper-bound stores use none_move). *)
        let pv = best_move :: pv_from_tt (P.do_move' pos best_move) tt curr_depth in
        instrumentation.on_pv { depth = curr_depth + 1; pv };
        let sorted_moves = sorted_moves |> List.map ~f:fst in
        if score_is_resolved_mate best_score (curr_depth + 1)
        then best_move
        else
          iterative_deepening
            (curr_depth + 1)
            sorted_moves
            tt
            killers
            history_tbl
            (Some best_score)))
    else List.hd_exn moves
  in
  let moves = generate_moves pos in
  if max_depth <= 0 then invalid_arg "depth needs to be > 0";
  if List.is_empty moves
  then T.none_move
  else iterative_deepening 0 moves (TT.mk ()) (Killer.mk ()) (History.mk ()) None
;;
