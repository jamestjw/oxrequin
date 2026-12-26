open Base
open Bitboard
open Types
module BB = Bitboard
module P = Position.Position

module MoveGen = struct
  type gen_type =
    | CAPTURES (* Generates all pseudo-legal captures plus queen promotions *)
    | QUIETS (* Generates all pseudo-legal non-captures and underpromotions *)
    (* Generates all pseudo-legal non-captures giving check,
       except castling and promotions *)
    | QUIET_CHECKS
    | EVASIONS (* Generates all pseudo-legal check evasions *)
    | NON_EVASIONS (* Generates all pseudo-legal captures and non-captures *)
  [@@deriving eq]

  let step_back dir sq = Types.sq_sub_dir sq dir |> Stdlib.Option.get

  let add_moves targets ~src_of moves =
    BB.fold_sq targets ~init:moves ~f:(fun moves dst ->
      Types.mk_move dst (src_of dst) :: moves)
  ;;

  let add_promotions gt dir ~is_capture targets moves =
    let to_queen, to_others =
      match gt with
      | EVASIONS | NON_EVASIONS -> true, true
      | CAPTURES -> true, is_capture
      | QUIETS -> false, not is_capture
      | QUIET_CHECKS -> false, false
    in
    BB.fold_sq targets ~init:moves ~f:(fun moves dst ->
      let src = step_back dir dst in
      let promote ppt =
        Types.mk_move ~move_type:Types.PROMOTION ~ppt:(Some ppt) dst src
      in
      let moves = if to_queen then promote Types.QUEEN :: moves else moves in
      if to_others
      then promote Types.ROOK :: promote Types.BISHOP :: promote Types.KNIGHT :: moves
      else moves)
  ;;

  let pawn_capture_directions = function
    | Types.WHITE -> Types.NORTH_EAST, Types.NORTH_WEST
    | Types.BLACK -> Types.SOUTH_WEST, Types.SOUTH_EAST
  ;;

  let add_pawn_pushes us gt pos ~pawns ~target moves =
    let up = Types.pawn_push_direction us in
    let advance pawns = BB.bb_and (BB.shift pawns up) (BB.bb_not (P.pieces pos)) in
    let third_rank =
      match us with
      | Types.WHITE -> BB.rank_3
      | Types.BLACK -> BB.rank_6
    in
    let once = advance pawns in
    let twice = advance (BB.bb_and once third_rank) in
    let once, twice =
      match gt with
      | EVASIONS -> BB.bb_and once target, BB.bb_and twice target
      | QUIET_CHECKS ->
        let them = Types.other_colour us in
        let their_king_sq = P.square_of_pt_and_colour pos Types.KING them in
        let direct = BB.pawn_attacks_bb_from_sq them their_king_sq in
        (* A pawn on the king's file still shields the king after a push. *)
        let shields =
          BB.bb_and
            (P.blockers_for_king pos them)
            (BB.bb_not (BB.file_bb_of_sq their_king_sq))
        in
        let shields_once = BB.shift shields up in
        let shields_twice = BB.shift shields_once up in
        ( BB.bb_and once (BB.bb_or direct shields_once)
        , BB.bb_and twice (BB.bb_or direct shields_twice) )
      | CAPTURES | QUIETS | NON_EVASIONS -> once, twice
    in
    moves
    |> add_moves once ~src_of:(step_back up)
    |> add_moves twice ~src_of:(fun dst -> step_back up (step_back up dst))
  ;;

  let add_pawn_promotions us gt pos ~pawns ~enemies ~target moves =
    if BB.bb_is_empty pawns
    then moves
    else (
      let up = Types.pawn_push_direction us in
      let right, left = pawn_capture_directions us in
      let pushes = BB.bb_and (BB.shift pawns up) (BB.bb_not (P.pieces pos)) in
      let pushes =
        if equal_gen_type gt EVASIONS then BB.bb_and pushes target else pushes
      in
      let captures dir = BB.bb_and (BB.shift pawns dir) enemies in
      moves
      |> add_promotions gt right ~is_capture:true (captures right)
      |> add_promotions gt left ~is_capture:true (captures left)
      |> add_promotions gt up ~is_capture:false pushes)
  ;;

  let add_pawn_captures us ~pawns ~enemies moves =
    let right, left = pawn_capture_directions us in
    let captures dir = BB.bb_and (BB.shift pawns dir) enemies in
    moves
    |> add_moves (captures right) ~src_of:(step_back right)
    |> add_moves (captures left) ~src_of:(step_back left)
  ;;

  let add_en_passant us gt pos ~pawns ~target moves =
    (* If the pawn that advanced two squares discovered a check, capturing it
       does not block the line. The line then crosses the square it came from. *)
    let is_discovered_check ep_square =
      equal_gen_type gt EVASIONS
      && Types.sq_plus_dir ep_square (Types.pawn_push_direction us)
         |> Stdlib.Option.get
         |> BB.contains target
    in
    match P.ep_square pos with
    | Some ep_square when not (is_discovered_check ep_square) ->
      let captors =
        BB.bb_and pawns (BB.pawn_attacks_bb_from_sq (Types.other_colour us) ep_square)
      in
      assert (BB.bb_not_zero captors);
      BB.fold_sq captors ~init:moves ~f:(fun moves src ->
        Types.mk_move ~move_type:Types.EN_PASSANT ep_square src :: moves)
    | _ -> moves
  ;;

  let generate_pawn_moves us gt pos target =
    let seventh_rank =
      match us with
      | Types.WHITE -> BB.rank_7
      | Types.BLACK -> BB.rank_2
    in
    (* When evading a check, the only useful capture is the checker. *)
    let enemies =
      match gt with
      | EVASIONS -> P.checkers pos
      | _ -> P.pieces_of_colour pos (Types.other_colour us)
    in
    let our_pawns = P.pieces_of_colour_and_pt pos us Types.PAWN in
    let promoting = BB.bb_and our_pawns seventh_rank in
    let pawns = BB.bb_and our_pawns (BB.bb_not seventh_rank) in
    let moves =
      if equal_gen_type gt CAPTURES
      then []
      else add_pawn_pushes us gt pos ~pawns ~target []
    in
    let moves = add_pawn_promotions us gt pos ~pawns:promoting ~enemies ~target moves in
    match gt with
    | QUIETS | QUIET_CHECKS -> moves
    | CAPTURES | EVASIONS | NON_EVASIONS ->
      moves
      |> add_pawn_captures us ~pawns ~enemies
      |> add_en_passant us gt pos ~pawns ~target
  ;;

  (* Generate non-king and non-pawn moves *)
  let generate_moves us pt checks pos target =
    let occupancy = P.pieces pos in
    let their_king_blockers = P.blockers_for_king pos @@ Types.other_colour us in
    let pt_check_squares = P.check_squares pos pt in
    let do_bb acc bb =
      let src_sq = BB.bb_to_square bb in
      let moves_bb = BB.attacks_bb_occupied pt src_sq occupancy |> BB.bb_and target in
      (* To check, you either move freely a blocker or make a direct check. *)
      let moves_bb =
        if
          checks
          (* Queens are filtered to their direct-check squares; other pieces
             can also give check by moving off a blocker square. *)
          (* If the piece is not a king blocker, then it won't be the case
             that any random move would give check, hence we filter out the
             moves.*)
          && (Types.equal_piece_type pt Types.QUEEN
              || BB.bb_is_empty (BB.bb_and_sq their_king_blockers src_sq))
        then BB.bb_and moves_bb pt_check_squares
        else moves_bb
      in
      BB.fold_sq
        ~init:acc
        ~f:(fun acc dst_sq -> Types.mk_move dst_sq src_sq :: acc)
        moves_bb
    in
    (match pt with
     | Types.KING | Types.PAWN -> failwith "Unsupported piece type"
     | _ -> ());
    BB.fold ~init:[] ~f:do_bb (P.pieces_of_colour_and_pt pos us pt)
  ;;

  let add_castling us pos ~king_sq moves =
    Types.castling_rights_for_colour us
    |> List.filter ~f:(fun right ->
      P.can_castle pos right && not (P.castling_impeded pos right))
    |> List.fold ~init:moves ~f:(fun moves right ->
      let rook_sq = P.castling_rook_square pos right |> Stdlib.Option.get in
      Types.mk_move ~move_type:Types.CASTLING rook_sq king_sq :: moves)
  ;;

  (* The destination may still be attacked. [P.legal] rejects those moves. *)
  let add_king_moves us gt pos ~king_sq ~target moves =
    let targets =
      match gt with
      | EVASIONS -> BB.bb_not (P.pieces_of_colour pos us)
      | CAPTURES | QUIETS | NON_EVASIONS -> target
      | QUIET_CHECKS ->
        (* A king only gives check by leaving the line on which it shields the
           other king. *)
        let them = Types.other_colour us in
        let their_king_sq = P.square_of_pt_and_colour pos Types.KING them in
        if BB.contains (P.blockers_for_king pos them) king_sq
        then BB.bb_and target (BB.bb_not (BB.attacks_bb Types.QUEEN their_king_sq))
        else BB.empty
    in
    let attacks = BB.attacks_bb Types.KING king_sq in
    let moves = add_moves (BB.bb_and attacks targets) ~src_of:(Fn.const king_sq) moves in
    match gt with
    | QUIETS | NON_EVASIONS -> add_castling us pos ~king_sq moves
    | CAPTURES | EVASIONS | QUIET_CHECKS -> moves
  ;;

  let generate_all us gt pos =
    let them = Types.other_colour us in
    let checks = equal_gen_type gt QUIET_CHECKS in
    let king_sq = P.square_of_pt_and_colour pos Types.KING us in
    let their_king_sq = P.square_of_pt_and_colour pos Types.KING them in
    let checkers = P.checkers pos in
    let target =
      match gt with
      | EVASIONS -> BB.between_bb king_sq (BB.bb_to_square (BB.lsb checkers))
      | NON_EVASIONS -> BB.bb_not (P.pieces_of_colour pos us)
      | CAPTURES -> P.pieces_of_colour pos them
      | QUIETS | QUIET_CHECKS -> BB.bb_not (P.pieces pos)
    in
    let target = BB.bb_and target (BB.bb_not (BB.square_bb their_king_sq)) in
    let moves =
      (* Only the king can move out of a double check. *)
      if BB.more_than_one checkers
      then []
      else (
        let moves = generate_pawn_moves us gt pos target in
        let moves = generate_moves us Types.KNIGHT checks pos target @ moves in
        let moves = generate_moves us Types.BISHOP checks pos target @ moves in
        let moves = generate_moves us Types.ROOK checks pos target @ moves in
        generate_moves us Types.QUEEN checks pos target @ moves)
    in
    add_king_moves us gt pos ~king_sq ~target moves
  ;;

  let generate_legal_for gt pos =
    assert (Bool.equal (equal_gen_type gt EVASIONS) (P.is_in_check pos));
    let us = P.side_to_move pos in
    let pinned = BB.bb_and (P.blockers_for_king pos us) (P.pieces_of_colour pos us) in
    let king_sq = P.square_of_pt_and_colour pos Types.KING us in
    generate_all us gt pos
    |> List.filter ~f:(fun move ->
      let src = Types.move_src move in
      let needs_check =
        BB.bb_not_zero (BB.sq_and_bb src pinned)
        || Types.equal_square src king_sq
        || Types.equal_move_type (Types.get_move_type move) Types.EN_PASSANT
      in
      (not needs_check) || P.legal pos move)
  ;;

  let generate_legal pos =
    generate_legal_for (if P.is_in_check pos then EVASIONS else NON_EVASIONS) pos
  ;;

  let has_legal_non_check_move pos =
    assert (not (P.is_in_check pos));
    let us = P.side_to_move pos in
    (* Most non-check nodes have a legal pawn push. Proving that cheaply avoids
     allocating a full move list merely to rule out stalemate. *)
    let unpinned_pawns =
      BB.bb_and
        (P.pieces_of_colour_and_pt pos us Types.PAWN)
        (BB.bb_not (P.blockers_for_king pos us))
    in
    let pawn_pushes =
      BB.bb_and
        (BB.shift unpinned_pawns (Types.pawn_push_direction us))
        (BB.bb_not (P.pieces pos))
    in
    BB.bb_not_zero pawn_pushes
    ||
    (* King mobility is a useful fast path in pawnless endgames. *)
    let king_sq = P.square_of_pt_and_colour pos Types.KING us in
    let king_targets =
      BB.bb_and (BB.attacks_bb Types.KING king_sq) (BB.bb_not (P.pieces_of_colour pos us))
    in
    BB.fold_sq king_targets ~init:false ~f:(fun found dst ->
      found || P.legal pos (Types.mk_move dst king_sq))
    || not (List.is_empty (generate_legal pos))
  ;;
end
