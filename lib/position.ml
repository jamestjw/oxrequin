open Base
open Bitboard
open Types
module UInt64 = U64.UInt64
module BB = Bitboard

module Position = struct
  type key = UInt64.t

  type by_colour =
    { white : BB.t
    ; black : BB.t
    }

  let no_colours = { white = BB.empty; black = BB.empty }

  let by_colour b = function
    | Types.WHITE -> b.white
    | Types.BLACK -> b.black
  ;;

  let toggle_piece_colour b piece sq =
    match Types.color_of_piece piece with
    | Types.WHITE -> { b with white = BB.bb_xor_sq b.white sq }
    | Types.BLACK -> { b with black = BB.bb_xor_sq b.black sq }
  ;;

  type by_type =
    { pawns : BB.t
    ; knights : BB.t
    ; bishops : BB.t
    ; rooks : BB.t
    ; queens : BB.t
    ; kings : BB.t
    }

  let no_pieces =
    { pawns = BB.empty
    ; knights = BB.empty
    ; bishops = BB.empty
    ; rooks = BB.empty
    ; queens = BB.empty
    ; kings = BB.empty
    }
  ;;

  let by_type b = function
    | Types.PAWN -> b.pawns
    | Types.KNIGHT -> b.knights
    | Types.BISHOP -> b.bishops
    | Types.ROOK -> b.rooks
    | Types.QUEEN -> b.queens
    | Types.KING -> b.kings
  ;;

  let toggle_piece_type b piece sq =
    match Types.type_of_piece piece with
    | Types.PAWN -> { b with pawns = BB.bb_xor_sq b.pawns sq }
    | Types.KNIGHT -> { b with knights = BB.bb_xor_sq b.knights sq }
    | Types.BISHOP -> { b with bishops = BB.bb_xor_sq b.bishops sq }
    | Types.ROOK -> { b with rooks = BB.bb_xor_sq b.rooks sq }
    | Types.QUEEN -> { b with queens = BB.bb_xor_sq b.queens sq }
    | Types.KING -> { b with kings = BB.bb_xor_sq b.kings sq }
  ;;

  type pins =
    { blockers : BB.t
    ; pinners : BB.t
    }

  type state_info =
    { (* These fields are copied when making a move *)
      material_key : key
    ; pawn_key : key
    ; psq_score : Score.t
    ; white_non_pawn_material : Types.value
    ; black_non_pawn_material : Types.value
    ; castling_rights : int
    ; (* 50-move rule counter, draw if this reaches 100 as we count in plies *)
      rule50 : int
    ; (* Plies since the last null move; repetition search cannot cross it. *)
      plies_from_null : int
    ; (* En passant square, i.e. the square that the enemy pawn will land on
       after capturing en passant. This conveniently handles the case when
       two possible pawns could capture en passant.*)
      ep_square : Types.square option
    ; (* Below are not copied when making a move (will be recomputed anyhow) *)
      key : key
    ; checkers_bb : BB.t
    ; previous : state_info option
    ; captured_piece : Types.piece option
    ; repetition : int
    ; mutable static_eval : Types.value
    ; mutable white_pins : pins or_null
    ; mutable black_pins : pins or_null
    ; (* Squares checked by each piece type *)
      mutable check_squares : by_type or_null
    }

  type t =
    { board : string
    ; by_type_bb : by_type
    ; by_colour_bb : by_colour
    ; (* Every square potentially contains a piece that is involved in
       some castling right. The int is the bitwise-or of all the
       involved castling rights. This means that when a piece on that
       square is moved or captured, then the value in the array is
       precisely the change in castling rights. *)
      castling_rights_mask : int array
    ; castling_rook_square : Types.square Map.M(CastlingRightCmp).t
    ; castling_path : BB.t Map.M(CastlingRightCmp).t
    ; game_ply : int
    ; side_to_move : Types.colour
    ; chess960 : bool
    ; st : state_info
    }

  let piece_at board sq =
    Types.piece_of_enum (Char.to_int board.[Types.square_to_enum sq])
  ;;

  let show { board; _ } =
    let res =
      List.fold
        ~init:"+---+---+---+---+---+---+---+---+\n"
        ~f:(fun acc rank ->
          let res =
            List.fold
              ~init:acc
              ~f:(fun acc file ->
                let to_add =
                  match piece_at board (Types.mk_square ~file ~rank) with
                  | Some piece -> Printf.sprintf "| %s " (Types.short_piece_name piece)
                  | None -> "|   "
                in
                acc ^ to_add)
              Types.all_files
          in
          res
          ^ Printf.sprintf
              "| %d\n\n+---+---+---+---+---+---+---+---+\n"
              (Types.rank_to_enum rank + 1))
        (List.rev Types.all_ranks)
    in
    res ^ "  a   b   c   d   e   f   g   h\n"
  ;;

  let side_to_move { side_to_move; _ } = side_to_move
  let is_white_to_move pos = Types.equal_colour (side_to_move pos) Types.WHITE
  let piece_on { board; _ } sq = piece_at board sq
  let piece_on_exn pos sq = piece_on pos sq |> Stdlib.Option.get
  let is_empty pos sq = piece_on pos sq |> Option.is_none
  let moved_piece pos m = piece_on pos @@ Types.move_src m
  let moved_piece_exn pos m = moved_piece pos m |> Stdlib.Option.get
  let pieces_of_pt { by_type_bb; _ } pt = by_type by_type_bb pt
  let rook_sliders pos = BB.bb_or pos.by_type_bb.rooks pos.by_type_bb.queens
  let bishop_sliders pos = BB.bb_or pos.by_type_bb.bishops pos.by_type_bb.queens
  let pieces_of_colour { by_colour_bb; _ } colour = by_colour by_colour_bb colour

  (* Get all pieces *)
  let pieces pos =
    BB.bb_or (pieces_of_colour pos Types.WHITE) (pieces_of_colour pos Types.BLACK)
  ;;

  let pieces_of_colour_and_pt pos colour pt =
    BB.bb_and (pieces_of_colour pos colour) (pieces_of_pt pos pt)
  ;;

  let count_by_colour_and_pt pos colour pt =
    BB.popcount (pieces_of_colour_and_pt pos colour pt)
  ;;

  let count_by_piece pos piece =
    count_by_colour_and_pt pos (Types.color_of_piece piece) (Types.type_of_piece piece)
  ;;

  (* When there is only one of this piece on the board, get its square. *)
  let square_of_pt_and_colour pos pt colour =
    assert (count_by_colour_and_pt pos colour pt = 1);
    pieces_of_colour_and_pt pos colour pt |> BB.bb_to_square
  ;;

  let ep_square { st = { ep_square; _ }; _ } = ep_square

  (* See if any pieces are in the castling path *)
  let castling_impeded ({ castling_path; _ } as pos) cr =
    match cr with
    | Types.WHITE_OO | Types.WHITE_OOO | Types.BLACK_OO | Types.BLACK_OOO ->
      BB.bb_and (pieces pos) (Utils.map_find castling_path cr ~default:BB.empty)
      |> BB.bb_not_zero
  ;;

  let castling_rook_square { castling_rook_square; _ } cr =
    match cr with
    | Types.WHITE_OO | Types.WHITE_OOO | Types.BLACK_OO | Types.BLACK_OOO ->
      Map.find castling_rook_square cr
  ;;

  let checkers { st = { checkers_bb; _ }; _ } = checkers_bb

  (* Based on a congruential pseudo-random number generator *)
  let make_key seed =
    UInt64.add 1442695040888963407L (UInt64.mul seed 6364136223846793005L)
  ;;

  let rule50_hash_threshold = 14
  let rule50_hash_bucket_size = 8

  (* Mix the halfmove clock into a TT key once it reaches 14 plies, grouping
     clocks into 8-ply buckets. For a prospective move, shift the threshold
     back one ply to account for the clock increment. *)
  let adjust_key50 { st = { rule50; _ }; _ } after_move k =
    let threshold =
      if after_move then rule50_hash_threshold - 1 else rule50_hash_threshold
    in
    if rule50 < threshold
    then k
    else
      UInt64.logxor k
      @@ make_key (UInt64.of_int ((rule50 - threshold) / rule50_hash_bucket_size))
  ;;

  let key ({ st = { key; _ }; _ } as pos) = adjust_key50 pos false @@ key
  let pawn_key { st = { pawn_key; _ }; _ } = pawn_key
  let material_key { st = { material_key; _ }; _ } = material_key
  let psq_score { st = { psq_score; _ }; _ } = psq_score

  let static_eval ({ st; _ } as pos) ~compute =
    if st.static_eval = Types.value_none
    then (
      let value = compute pos in
      st.static_eval <- value;
      value)
    else st.static_eval
  ;;

  let set_static_eval { st; _ } value = st.static_eval <- value

  let non_pawn_material_for_colour { st; _ } = function
    | Types.WHITE -> st.white_non_pawn_material
    | Types.BLACK -> st.black_non_pawn_material
  ;;

  let non_pawn_material pos =
    non_pawn_material_for_colour pos Types.WHITE
    + non_pawn_material_for_colour pos Types.BLACK
  ;;

  let game_ply { game_ply; _ } = game_ply

  (* Half-moves since the last pawn move or capture, for the 50-move rule. *)
  let rule50_count { st = { rule50; _ }; _ } = rule50
  let has_castling_rights { st = { castling_rights; _ }; _ } = castling_rights <> 0

  let can_castle { st = { castling_rights; _ }; _ } cr =
    Types.castling_right_to_enum cr land castling_rights <> 0
  ;;

  (* True when the move captures a piece, including en passant. *)
  let is_capture pos m =
    assert (Types.move_is_ok m);
    (* If the destination square is already occupied, then this is a capture. *)
    ((not (is_empty pos @@ Types.move_dst m))
     && not (Types.equal_move_type (Types.get_move_type m) Types.CASTLING))
    || Types.equal_move_type (Types.get_move_type m) Types.EN_PASSANT
  ;;

  let captured_piece { st = { captured_piece; _ }; _ } = captured_piece

  let put_piece pos piece sq =
    assert (is_empty pos sq);
    let board = Bytes.of_string pos.board in
    Bytes.set
      board
      (Types.square_to_enum sq)
      (Char.of_int_exn (Types.piece_to_enum piece));
    { pos with
      by_type_bb = toggle_piece_type pos.by_type_bb piece sq
    ; by_colour_bb = toggle_piece_colour pos.by_colour_bb piece sq
    ; board = Bytes.unsafe_to_string ~no_mutation_while_string_reachable:board
    }
  ;;

  (*
     * Implements Marcel van Kervinck's cuckoo algorithm to detect repetition of positions
   * for 3-fold repetition draws. The algorithm uses two hash tables with Zobrist hashes
   * to allow fast detection of recurring positions. For details see:
   * http://web.archive.org/web/20201107002606/https://marcelk.net/2013-04-06/paper/upcoming-rep-v2.pdf
  *)

  type zobrist =
    { psq : key array array
    ; en_passant : key array
    ; castling : key array
    ; side : key
    ; no_pawns : key
    }

  (* First and second hash functions for indexing the cuckoo tables *)
  (*  h & 0x1fff *)
  let h1 h = UInt64.to_int @@ UInt64.logand h @@ UInt64.of_int 0x1fff

  (* (h >> 16) & 0x1fff *)
  let h2 h =
    UInt64.to_int @@ (UInt64.shift_right h 16 |> UInt64.logand @@ UInt64.of_int 0x1fff)
  ;;

  (* Cuckoo tables with Zobrist hashes of valid reversible moves, and the moves themselves *)
  let cuckoo = Array.create ~len:8192 UInt64.zero
  let cuckoo_move = Array.create ~len:8192 Types.none_move

  (* TODO: Test that this is right, but how? *)
  let zobrist_data =
    (* Helper function *)
    let rec insert_cuckoo key move i =
      let key' = Array.get cuckoo i in
      let move' = Array.get cuckoo_move i in
      Array.set cuckoo i key;
      Array.set cuckoo_move i move;
      if Types.equal_move move' Types.none_move
      then
        (* This is an empty slot so we are done *)
        ()
      else (
        (* Push victim to alternative slot *)
        let i = if i = h1 key then h2 key else h1 key in
        insert_cuckoo key' move' i)
    in
    Random.init 42;
    (* TODO: Find a better seed? *)
    let gen_uint64 () = Random.bits64 () |> UInt64.of_int64 in
    let psq =
      Array.make_matrix
        ~dimx:(List.length Types.all_pieces)
        ~dimy:(List.length Types.all_squares)
        UInt64.zero
    in
    let en_passant = Array.create ~len:(List.length Types.all_files) UInt64.zero in
    let castling = Array.create ~len:Types.castling_right_num_combinations UInt64.zero in
    let side = gen_uint64 () in
    let no_pawns = gen_uint64 () in
    List.iter
      (List.cartesian_product Types.all_pieces Types.all_squares)
      ~f:(fun (piece, sq) ->
        Utils.matrix_set
          psq
          (Types.piece_to_enum piece)
          (Types.square_to_enum sq)
          (gen_uint64 ()));
    List.iter Types.all_files ~f:(fun file ->
      Array.set en_passant (Types.file_to_enum file) (gen_uint64 ()));
    List.iter
      Utils.(0 -- (Types.castling_right_num_combinations - 1))
      ~f:(fun i -> Array.set castling i (gen_uint64 ()));
    (* Setup tables with all possible piece movements, we ignore pawn moves as they
       reset the repetition count *)
    let count = ref 0 in
    List.iter Types.all_pieces ~f:(fun piece ->
      ignore
      @@ List.fold
           ~init:(List.tl_exn Types.all_squares)
           ~f:(fun other_sqs s1 ->
             let s1_enum = Types.square_to_enum s1 in
             List.iter other_sqs ~f:(fun s2 ->
               let s2_enum = Types.square_to_enum s2 in
               let piece_type = Types.type_of_piece piece in
               if
                 (not (Types.equal_piece_type piece_type Types.PAWN))
                 && (BB.bb_not_zero
                     @@ (BB.attacks_bb_occupied piece_type s1 BB.empty |> BB.sq_and_bb s2)
                    )
               then (
                 let piece_enum = Types.piece_to_enum piece in
                 let m = Types.mk_move s2 s1 in
                 let key =
                   UInt64.Infix.(
                     Utils.matrix_get psq piece_enum s1_enum
                     lxor Utils.matrix_get psq piece_enum s2_enum
                     lxor side)
                 in
                 let i = h1 key in
                 insert_cuckoo key m i;
                 count := !count + 1));
             List.tl other_sqs |> Option.value ~default:[])
           Types.all_squares);
    assert (!count = 3668);
    { psq; en_passant; castling; side; no_pawns }
  ;;

  let get_zobrist_psq piece sq =
    Utils.matrix_get
      zobrist_data.psq
      (Types.piece_to_enum piece)
      (Types.square_to_enum sq)
  ;;

  let get_zobrist_psq_with_count piece count =
    Utils.matrix_get zobrist_data.psq (Types.piece_to_enum piece) count
  ;;

  let get_zobrist_ep sq =
    Array.get zobrist_data.en_passant (Types.file_of_sq sq |> Types.file_to_enum)
  ;;

  let toggle_piece_key key piece sq = UInt64.logxor key (get_zobrist_psq piece sq)

  let toggle_ep_key key ep_square =
    Option.fold ep_square ~init:key ~f:(fun key sq ->
      UInt64.logxor key (get_zobrist_ep sq))
  ;;

  let toggle_castling_key key rights = UInt64.logxor key zobrist_data.castling.(rights)

  let signed_psq_value piece sq =
    let colour = Types.color_of_piece piece in
    let colour_idx = Types.colour_to_enum colour in
    let pt_idx = Types.type_of_piece piece |> Types.piece_type_to_enum in
    let sq_idx = Types.square_to_enum sq in
    let s =
      Utils.matrix_get
        (Array.get Psqt.piece_square_table_for_colour colour_idx)
        pt_idx
        sq_idx
    in
    match colour with
    | Types.WHITE -> s
    | Types.BLACK -> Score.neg s
  ;;

  (* TODO: Test this function *)
  let set_castling_right
        ({ st; castling_rights_mask; castling_rook_square; castling_path; _ } as pos)
        colour
        rook_sq
    =
    let king_sq = square_of_pt_and_colour pos Types.KING colour in
    let cr =
      (* If king < rook, i.e. the king is on the left of the rook, that means that
         we are dealing with kingside castling. *)
      match colour, Types.compare_square king_sq rook_sq < 0 with
      | WHITE, true -> Types.WHITE_OO
      | WHITE, false -> Types.WHITE_OOO
      | BLACK, true -> Types.BLACK_OO
      | BLACK, false -> Types.BLACK_OOO
    in
    let cr_enum = Types.castling_right_to_enum cr in
    let castling_rights_mask =
      Array.mapi castling_rights_mask ~f:(fun i mask ->
        if i = Types.square_to_enum king_sq || i = Types.square_to_enum rook_sq
        then mask lor cr_enum
        else mask)
    in
    let st = { st with castling_rights = st.castling_rights lor cr_enum } in
    let castling_rook_square = Map.set castling_rook_square ~key:cr ~data:rook_sq in
    let king_dest_sq =
      Types.relative_sq colour
      @@ if Types.is_kingside_castling cr then Types.G1 else Types.C1
    in
    let rook_dest_sq =
      Types.relative_sq colour
      @@ if Types.is_kingside_castling cr then Types.F1 else Types.D1
    in
    (* The squares that the rook and king need to traverse in order to castle
       (this includes the destination squares of both pieces). We ignore the
       current squares of the king and rook because the pieces may 'cross' each
       other in chess960. *)
    let path =
      BB.Infix.(
        (BB.between_bb rook_sq rook_dest_sq || BB.between_bb king_sq king_dest_sq)
        & BB.bb_not (BB.square_bb king_sq || BB.square_bb rook_sq))
    in
    let castling_path = Map.set castling_path ~key:cr ~data:path in
    { pos with st; castling_rights_mask; castling_rook_square; castling_path }
  ;;

  let find_pins pos colour =
    let king_sq = square_of_pt_and_colour pos Types.KING colour in
    let our_pieces = pieces_of_colour pos colour in
    (* Snipers are enemy sliders that attack `king_sq` when other snipers are
       not in the way. *)
    let snipers =
      BB.Infix.(
        ((BB.attacks_bb Types.ROOK king_sq & rook_sliders pos)
         || (BB.attacks_bb Types.BISHOP king_sq & bishop_sliders pos))
        & pieces_of_colour pos (Types.other_colour colour))
    in
    let occupancy = BB.bb_xor (pieces pos) snipers in
    let rec do_snipers snipers blockers pinners =
      if BB.bb_not_zero snipers
      then (
        let sniper_bb, others = BB.pop_lsb snipers in
        let sniper_sq = BB.bb_to_square sniper_bb in
        (* This will not include the sniper itself as it won't be in
           `occupancy` *)
        let between = BB.between_bb king_sq sniper_sq |> BB.bb_and occupancy in
        if BB.bb_is_empty between || BB.more_than_one between
        then do_snipers others blockers pinners
        else (
          (* If the piece is ours, then the sniper is pinning it to our king *)
          let pins_ours = BB.bb_not_zero (BB.bb_and between our_pieces) in
          do_snipers
            others
            (BB.bb_or blockers between)
            (if pins_ours then BB.bb_or pinners sniper_bb else pinners)))
      else { blockers; pinners }
    in
    do_snipers snipers BB.empty BB.empty
  ;;

  let pins ({ st; _ } as pos) colour =
    let known =
      match colour with
      | Types.WHITE -> st.white_pins
      | Types.BLACK -> st.black_pins
    in
    match known with
    | This pins -> pins
    | Null ->
      let pins = find_pins pos colour in
      (match colour with
       | Types.WHITE -> st.white_pins <- This pins
       | Types.BLACK -> st.black_pins <- This pins);
      pins
  ;;

  let blockers_for_king pos colour = (pins pos colour).blockers
  let pinners pos colour = (pins pos (Types.other_colour colour)).pinners

  let find_check_squares pos =
    let enemy_colour = Types.other_colour (side_to_move pos) in
    let king_sq = square_of_pt_and_colour pos Types.KING enemy_colour in
    let all_pieces = pieces pos in
    let bishop_attacks = BB.attacks_bb_occupied Types.BISHOP king_sq all_pieces in
    let rook_attacks = BB.attacks_bb_occupied Types.ROOK king_sq all_pieces in
    { pawns = BB.pawn_attacks_bb_from_sq enemy_colour king_sq
    ; knights = BB.attacks_bb Types.KNIGHT king_sq
    ; bishops = bishop_attacks
    ; rooks = rook_attacks
    ; queens = BB.bb_or bishop_attacks rook_attacks
    ; kings = BB.empty
    }
  ;;

  (* Get squares from which we would check the enemy king *)
  let check_squares ({ st; _ } as pos) pt =
    match st.check_squares with
    | This squares -> by_type squares pt
    | Null ->
      let squares = find_check_squares pos in
      st.check_squares <- This squares;
      by_type squares pt
  ;;

  let attackers_to_occupied pos sq occupied =
    let pieces_of_colour_and_pt = pieces_of_colour_and_pt pos in
    let pieces_of_pt = pieces_of_pt pos in
    BB.pawn_attacks_bb_from_sq Types.BLACK sq
    |> BB.bb_and (pieces_of_colour_and_pt Types.WHITE Types.PAWN)
    |> BB.bb_or
         (BB.pawn_attacks_bb_from_sq Types.WHITE sq
          |> BB.bb_and (pieces_of_colour_and_pt Types.BLACK Types.PAWN))
    |> BB.bb_or (BB.attacks_bb Types.KNIGHT sq |> BB.bb_and (pieces_of_pt Types.KNIGHT))
    |> BB.bb_or
         (BB.attacks_bb_occupied Types.ROOK sq occupied |> BB.bb_and (rook_sliders pos))
    |> BB.bb_or
         (BB.attacks_bb_occupied Types.BISHOP sq occupied
          |> BB.bb_and (bishop_sliders pos))
    |> BB.bb_or (BB.attacks_bb Types.KING sq |> BB.bb_and (pieces_of_pt Types.KING))
  ;;

  let attackers_to_sq pos sq = attackers_to_occupied pos sq (pieces pos)

  let square_behind colour sq =
    Types.sq_sub_dir sq (Types.pawn_push_direction colour) |> Stdlib.Option.get
  ;;

  (* Castling is encoded as the king capturing its own rook. Both end on the
     same squares in Chess960 as in standard chess. *)
  let castled_king_sq us ~king ~rook =
    Types.relative_sq
      us
      (if Types.compare_square rook king > 0 then Types.G1 else Types.C1)
  ;;

  let castled_rook_sq us ~king ~rook =
    Types.relative_sq
      us
      (if Types.compare_square rook king > 0 then Types.F1 else Types.D1)
  ;;

  let is_pawn piece = Types.equal_piece_type Types.PAWN (Types.type_of_piece piece)

  let toggle_pawn_key key piece sq =
    if is_pawn piece then toggle_piece_key key piece sq else key
  ;;

  let non_pawn_value colour piece =
    if Types.equal_colour colour (Types.color_of_piece piece) && not (is_pawn piece)
    then Types.piece_value piece
    else 0
  ;;

  let set_state ({ side_to_move = us; st; _ } as pos) =
    let fold_pieces ~init ~f =
      BB.fold_sq (pieces pos) ~init ~f:(fun acc sq -> f acc (piece_on_exn pos sq) sq)
    in
    let non_pawn_material colour =
      fold_pieces ~init:0 ~f:(fun sum piece _ -> sum + non_pawn_value colour piece)
    in
    let side_key =
      match us with
      | Types.WHITE -> UInt64.zero
      | Types.BLACK -> zobrist_data.side
    in
    let key = fold_pieces ~init:side_key ~f:toggle_piece_key in
    let key = toggle_castling_key (toggle_ep_key key st.ep_square) st.castling_rights in
    let material_key =
      List.fold Types.all_pieces ~init:UInt64.zero ~f:(fun key piece ->
        List.init (count_by_piece pos piece) ~f:(get_zobrist_psq_with_count piece)
        |> List.fold ~init:key ~f:UInt64.logxor)
    in
    { pos with
      st =
        { st with
          key
        ; pawn_key = fold_pieces ~init:zobrist_data.no_pawns ~f:toggle_pawn_key
        ; material_key
        ; psq_score =
            fold_pieces ~init:Score.zero ~f:(fun score piece sq ->
              Score.add score (signed_psq_value piece sq))
        ; checkers_bb =
            BB.bb_and
              (attackers_to_sq pos (square_of_pt_and_colour pos Types.KING us))
              (pieces_of_colour pos (Types.other_colour us))
        ; white_non_pawn_material = non_pawn_material Types.WHITE
        ; black_non_pawn_material = non_pawn_material Types.BLACK
        }
    }
  ;;

  (* TODO: Unit test this *)
  let legal ({ side_to_move = us; chess960; _ } as pos) m =
    assert (Types.move_is_ok m);
    let src = Types.move_src m in
    let dst = Types.move_dst m in
    let them = Types.other_colour us in
    (* Some sanity checks,
       1. Moved piece is our colour
       2. There is exactly one king of our colour on the board *)
    (* TODO: Can I add compile time constant for debugging? *)
    (* if moved_piece pos m |> Option.is_none *)
    (* then Stdlib.Printf.printf "move %s pos:\n%s\n" (Types.show_move m) (show pos); *)
    assert (Types.equal_colour us @@ Types.color_of_piece @@ moved_piece_exn pos m);
    assert (
      Types.equal_piece
        (piece_on_exn pos @@ square_of_pt_and_colour pos Types.KING us)
        (Types.mk_piece us Types.KING));
    if Types.equal_move_type (Types.get_move_type m) Types.EN_PASSANT
    then (
      (* TODO: Check if move generation would still generate this move if
         we are in check, if that's the case, fix the below description! *)
      (* En passant would be legal as long as the king is not under attack after
         the move, i.e. this also handles the case where the king is already in
         check as capturing en passant never blocks checks. *)
      let king_sq = square_of_pt_and_colour pos Types.KING us in
      (* The captured pawn is one square behind our destination *)
      let captured_sq =
        Types.sq_sub_dir dst (Types.pawn_push_direction us) |> Stdlib.Option.get
      in
      let occupied =
        pieces pos |> BB.sq_xor_bb src |> BB.sq_xor_bb captured_sq |> BB.sq_or_bb dst
      in
      assert (Types.equal_square dst (Stdlib.Option.get @@ ep_square pos));
      assert (Types.equal_piece (moved_piece_exn pos m) (Types.mk_piece us Types.PAWN));
      assert (
        Types.equal_piece (piece_on_exn pos captured_sq) (Types.mk_piece them Types.PAWN));
      assert (piece_on pos dst |> Option.is_none);
      (* Test that the king is not in ray of an enemy slider. *)
      BB.bb_is_empty
        (BB.attacks_bb_occupied Types.ROOK king_sq occupied
         |> BB.bb_and (rook_sliders pos)
         |> BB.bb_and (pieces_of_colour pos them))
      && BB.bb_is_empty
           (BB.attacks_bb_occupied Types.BISHOP king_sq occupied
            |> BB.bb_and (bishop_sliders pos)
            |> BB.bb_and (pieces_of_colour pos them)))
    else if Types.equal_move_type (Types.get_move_type m) Types.CASTLING
    then (
      (* Castling moves generation does not check if the castling path is clear of
         enemy attacks, it relies on this function to verify that. *)
      (* After castling, the rook and king final positions are the same in
         Chess960 as they would be in standard chess. *)
      let dst =
        (* We store the position of the rook as the destination *)
        Types.relative_sq
          us
          (if Types.compare_square dst src > 0 then Types.G1 else Types.C1)
      in
      (* Get a direction that we will use to trace our steps to see if the
         king was ever exposed. *)
      let step = if Types.compare_square dst src > 0 then Types.WEST else Types.EAST in
      let rec is_path_safe curr_sq =
        (* Check all squares in the path between src (exclusive) and
           dst (inclusive) *)
        if Types.equal_square curr_sq src
        then true
        else if
          attackers_to_sq pos curr_sq
          |> BB.bb_and @@ pieces_of_colour pos them
          |> BB.bb_not_zero
        then false
        else is_path_safe (Types.sq_plus_dir curr_sq step |> Stdlib.Option.get)
      in
      (* In chess960, the rook could be shielding the king from some sideway
         attack, it which case we would not be able to castle, e.g.
         an enemy queen on A1 when the rook is on B1. *)
      is_path_safe dst
      && ((not chess960)
          || BB.bb_is_empty (blockers_for_king pos us |> BB.sq_and_bb @@ Types.move_dst m)
         ))
    else if
      Types.equal_piece_type Types.KING @@ Types.type_of_piece @@ piece_on_exn pos src
    then
      (* If the moving piece is a king, check whether the destination square is
         attacked by the opponent. *)
      attackers_to_occupied pos dst (pieces pos |> BB.sq_xor_bb src)
      |> BB.bb_and @@ pieces_of_colour pos them
      |> BB.bb_is_empty
    else
      (* We have a non-king move, it would be legal as long as the piece is
         not pinned. If it is, then it needs to be moving along the ray between
         the king and the pinner. *)
      BB.bb_and_sq (blockers_for_king pos us) src |> BB.bb_is_empty
      || BB.aligned src dst (square_of_pt_and_colour pos Types.KING us)
  ;;

  (* Takes a random move and tests whether the move is
     pseudo-legal. It is used to validate moves from TT that can be corrupted
     due to SMP concurrent access or hash position key aliasing. *)
  (* TODO: This huge function must be unit tested *)
  let pseudo_legal ({ side_to_move = us; _ } as pos) m =
    let them = Types.other_colour us in
    let src = Types.move_src m in
    let dst = Types.move_dst m in
    let our_pieces = pieces_of_colour pos us in
    let their_pieces = pieces_of_colour pos them in
    let all_pieces = pieces pos in
    let move_type = Types.get_move_type m in
    let piece = moved_piece pos m in
    let on_backrank = BB.bb_not_zero (BB.bb_or BB.rank_8 BB.rank_1 |> BB.sq_and_bb dst) in
    match piece with
    | None -> false
    | Some piece ->
      let piece_type = Types.type_of_piece piece in
      let in_check = BB.bb_not_zero @@ checkers pos in
      let evasion_allows_dst () =
        let checkers' = checkers pos in
        if not in_check
        then true
        else if Types.equal_piece_type Types.KING piece_type
        then
          BB.bb_is_empty
            (attackers_to_occupied pos dst (BB.bb_xor_sq all_pieces src)
             |> BB.bb_and their_pieces)
        else if BB.more_than_one checkers'
        then false
        else
          BB.bb_not_zero
            (BB.between_bb
               (square_of_pt_and_colour pos Types.KING us)
               (BB.lsb checkers' |> BB.bb_to_square)
             |> BB.sq_and_bb dst)
      in
      if not @@ Types.equal_colour us @@ Types.color_of_piece piece
      then false
      else (
        match move_type with
        | Types.NORMAL ->
          if BB.bb_not_zero (BB.bb_and_sq our_pieces dst)
          then false
          else if Types.equal_piece_type piece_type Types.PAWN && on_backrank
          then false
          else if Types.equal_piece_type piece_type Types.PAWN
          then (
            let is_pawn_capture =
              BB.bb_not_zero
                (BB.pawn_attacks_bb_from_sq us src
                 |> BB.bb_and their_pieces
                 |> BB.sq_and_bb dst)
            in
            let is_single_push =
              Option.value_map
                (Types.sq_plus_dir src (Types.pawn_push_direction us))
                ~default:false
                ~f:(fun sq -> Types.equal_square sq dst)
              && is_empty pos dst
            in
            let is_double_push =
              Option.value_map
                (Types.sq_plus_dir_twice src (Types.pawn_push_direction us))
                ~default:false
                ~f:(fun sq -> Types.equal_square sq dst)
              && (Types.equal_rank Types.RANK_2 @@ Types.relative_rank_of_sq us src)
              && is_empty pos dst
              && Option.value_map
                   (Types.sq_sub_dir dst (Types.pawn_push_direction us))
                   ~default:false
                   ~f:(is_empty pos)
            in
            (is_pawn_capture || is_single_push || is_double_push) && evasion_allows_dst ())
          else if
            BB.bb_is_empty
              (BB.attacks_bb_occupied piece_type src all_pieces |> BB.sq_and_bb dst)
          then false
          else evasion_allows_dst ()
        | Types.PROMOTION ->
          if
            (not (Types.equal_piece_type piece_type Types.PAWN))
            || (not on_backrank)
            || Option.is_none (Types.get_ppt m)
            || BB.bb_not_zero (BB.bb_and_sq our_pieces dst)
          then false
          else (
            let is_capture_promo =
              BB.bb_not_zero
                (BB.pawn_attacks_bb_from_sq us src
                 |> BB.bb_and their_pieces
                 |> BB.sq_and_bb dst)
            in
            let is_push_promo =
              Option.value_map
                (Types.sq_plus_dir src (Types.pawn_push_direction us))
                ~default:false
                ~f:(fun sq -> Types.equal_square sq dst)
              && is_empty pos dst
            in
            (is_capture_promo || is_push_promo) && evasion_allows_dst ())
        | Types.EN_PASSANT ->
          if
            (not (Types.equal_piece_type piece_type Types.PAWN))
            || not
                 (Option.value_map
                    (ep_square pos)
                    ~default:false
                    ~f:(Types.equal_square dst))
          then false
          else
            Option.value_map
              (Types.sq_sub_dir dst (Types.pawn_push_direction us))
              ~default:false
              ~f:(fun captured_sq ->
                BB.bb_not_zero (BB.pawn_attacks_bb_from_sq us src |> BB.sq_and_bb dst)
                && is_empty pos dst
                && Option.value_map (piece_on pos captured_sq) ~default:false ~f:(fun p ->
                  Types.equal_piece p (Types.mk_piece them Types.PAWN))
                && legal pos m)
        | Types.CASTLING ->
          if
            (not (Types.equal_piece_type piece_type Types.KING))
            || Option.is_some (Types.get_ppt m)
            || not (BB.bb_not_zero (BB.bb_and_sq our_pieces dst))
          then false
          else (
            let is_kingside = Types.compare_square dst src > 0 in
            let cr = Types.mk_castling_right ~color:us ~is_kingside in
            can_castle pos cr
            && Option.exists (castling_rook_square pos cr) ~f:(Types.equal_square dst)
            && (not (castling_impeded pos cr))
            && not in_check))
  ;;

  (* Tests whether a pseudo-legal move gives a check *)
  (* TODO: Unit test this *)
  let gives_check ({ side_to_move = us; _ } as pos) m =
    assert (Types.move_is_ok m);
    match moved_piece pos m with
    | None -> failwith "Move source contains no piece"
    | Some piece ->
      let pt = Types.type_of_piece piece in
      let src = Types.move_src m in
      let dst = Types.move_dst m in
      let them = Types.other_colour us in
      let their_king_sq = square_of_pt_and_colour pos Types.KING them in
      assert (Types.equal_colour us @@ Types.color_of_piece piece);
      (* Direct check? i.e. the piece moves to a square where it
           checks the enemy king. *)
      if BB.bb_not_zero (check_squares pos pt |> BB.sq_and_bb dst)
      then
        true
        (* Discovered check? If the enemy king's blocker moves away from
             the ray so it no longer shields the king. *)
      else if BB.bb_not_zero (blockers_for_king pos them |> BB.sq_and_bb src)
      then
        (* If the piece is no longer aligned with the enemy king OR
             the moved piece is a KING and he is castling away. Now, for
             the king to be the shield of a discovered check, it must mean
             that the enemy king is on the same rank as the other king, and
             is shielding a check from the rook, hence, castling would
             definitely deliver a check. *)
        (not @@ BB.aligned src dst their_king_sq)
        || (Types.equal_move_type Types.CASTLING @@ Types.get_move_type m)
      else (
        match Types.get_move_type m with
        (* We already checked all possible ways for a normal move to deliver
             check *)
        | Types.NORMAL -> false
        | Types.PROMOTION ->
          (* Will a newly promoted piece directly attack the king? *)
          BB.bb_not_zero
            (BB.attacks_bb_occupied
               (Stdlib.Option.get @@ Types.get_ppt m)
               dst
               (pieces pos |> BB.sq_xor_bb src)
             |> BB.sq_and_bb their_king_sq)
        | Types.EN_PASSANT ->
          (* We have already handled the normal checks, here we just need
                 to see if the removal of the captured pawn delivers a discovered
                 check. *)
          let cap_sq =
            Types.mk_square ~file:(Types.file_of_sq dst) ~rank:(Types.rank_of_sq src)
          in
          let b =
            pieces pos |> BB.sq_xor_bb src |> BB.sq_xor_bb cap_sq |> BB.sq_or_bb dst
          in
          BB.bb_or
            (BB.attacks_bb_occupied Types.ROOK their_king_sq b
             |> BB.bb_and (rook_sliders pos)
             |> BB.bb_and (pieces_of_colour pos us))
            (BB.attacks_bb_occupied Types.BISHOP their_king_sq b
             |> BB.bb_and (bishop_sliders pos)
             |> BB.bb_and (pieces_of_colour pos us))
          |> BB.bb_not_zero
        | Types.CASTLING ->
          (* We have the KING on the src sq and the ROOK on the dst sq,
                 we just need to determine if a ROOK on its new square would
                 be a check. *)
          let rook_dst =
            (* Essentially checking if the ROOK is on the right of the
                   KING *)
            Types.relative_sq
              us
              (if Types.compare_square dst src > 0 then Types.F1 else Types.D1)
          in
          check_squares pos Types.ROOK |> BB.sq_and_bb rook_dst |> BB.bb_not_zero)
  ;;

  (* Performs some consistency checks for the position object
     and raise an assert if something wrong is detected.
     This is meant to be helpful when debugging. *)
  let pos_is_ok ({ side_to_move; board; castling_rights_mask; _ } as pos) =
    let fast = true in
    let them = Types.other_colour side_to_move in
    (* Check that kings are where they should be *)
    assert (
      Types.equal_piece Types.W_KING
      @@ piece_on_exn pos (square_of_pt_and_colour pos Types.KING Types.WHITE));
    assert (
      Types.equal_piece Types.B_KING
      @@ piece_on_exn pos (square_of_pt_and_colour pos Types.KING Types.BLACK));
    (* Check that *)
    (match ep_square pos with
     | Some sq ->
       assert (Types.equal_rank Types.RANK_6 @@ Types.relative_rank_of_sq side_to_move sq)
     | None -> ());
    if fast
    then true
    else (
      (* Check king count *)
      assert (count_by_piece pos Types.W_KING = 1);
      assert (count_by_piece pos Types.B_KING = 1);
      (* It musn't be the case that the king of the opposing player is under
         attack on our turn. *)
      assert (
        attackers_to_sq pos (square_of_pt_and_colour pos Types.KING them)
        |> BB.bb_and (pieces_of_colour pos side_to_move)
        |> BB.bb_is_empty);
      (* No pawns on the first and eight rank *)
      assert (
        pieces_of_pt pos Types.PAWN
        |> BB.bb_and (BB.bb_or BB.rank_1 BB.rank_8)
        |> BB.bb_is_empty);
      assert (count_by_piece pos Types.W_PAWN <= 8);
      assert (count_by_piece pos Types.B_PAWN <= 8);
      (* Check bitboards*)

      (* Pieces of both colours do not overlap *)
      assert (
        pieces_of_colour pos Types.WHITE
        |> BB.bb_and (pieces_of_colour pos Types.BLACK)
        |> BB.bb_is_empty);
      (* white | black == all pieces *)
      assert (
        BB.equal
          (pieces_of_colour pos Types.WHITE |> BB.bb_or (pieces_of_colour pos Types.BLACK))
          (pieces pos));
      assert (BB.popcount (pieces_of_colour pos Types.WHITE) <= 16);
      assert (BB.popcount (pieces_of_colour pos Types.BLACK) <= 16);
      (* Different piece types do not overlap *)
      List.iter
        (List.cartesian_product Types.all_piece_types Types.all_piece_types)
        ~f:(fun (pt1, pt2) ->
          if not @@ Types.equal_piece_type pt1 pt2
          then
            assert (
              pieces_of_pt pos pt1 |> BB.bb_and (pieces_of_pt pos pt2) |> BB.bb_is_empty));
      (* Check piece counts *)
      List.iter Types.all_pieces ~f:(fun pc ->
        assert (
          String.count board ~f:(fun ch -> Char.to_int ch = Types.piece_to_enum pc)
          = count_by_piece pos pc));
      (* Check castling rights *)
      List.iter
        [ Types.WHITE, Types.WHITE_OO
        ; Types.WHITE, Types.WHITE_OOO
        ; Types.BLACK, Types.BLACK_OO
        ; Types.BLACK, Types.BLACK_OOO
        ]
        ~f:(fun (colour, cr) ->
          if can_castle pos cr
          then (
            let cr_enum = Types.castling_right_to_enum cr in
            let crsq = castling_rook_square pos cr |> Stdlib.Option.get in
            (* Check that castling rook square is right *)
            assert (
              Types.equal_piece (Types.mk_piece colour Types.ROOK) (piece_on_exn pos crsq));
            (* Check that the rook has the right castling rights mask *)
            assert (castling_rights_mask.(Types.square_to_enum crsq) = cr_enum);
            (* Check that the king also has the right mask *)
            assert (
              castling_rights_mask.(Types.square_to_enum
                                      (square_of_pt_and_colour pos Types.KING colour))
              land cr_enum
              = cr_enum)));
      true)
  ;;

  let new_st () =
    { material_key = UInt64.zero
    ; pawn_key = UInt64.zero
    ; psq_score = Score.zero
    ; white_non_pawn_material = 0
    ; black_non_pawn_material = 0
    ; castling_rights = 0
    ; rule50 = 0
    ; plies_from_null = 0
    ; ep_square = None
    ; previous = None
    ; key = UInt64.zero
    ; checkers_bb = BB.empty
    ; captured_piece = None
    ; repetition = 0
    ; static_eval = Types.value_none
    ; white_pins = Null
    ; black_pins = Null
    ; check_squares = Null
    }
  ;;

  (* Three possible values,
     - 0 : No repetition
     - >0 : Distance from the previous occurrence of this position
     - <0 : Distance from the previous occurence and is a 3-fold *)
  let get_repetition_info previous ~key ~rule50 ~plies_from_null =
    (* Take two steps back along the chain *)
    let get_prev st = Stdlib.Option.get @@ (Stdlib.Option.get st.previous).previous in
    let end_idx = Int.min rule50 plies_from_null in
    let rec helper i stp =
      if i <= end_idx
      then (
        let stp = get_prev stp in
        if UInt64.equal key stp.key
        then
          (* If that position has already repeated, then this will
             be a 3-fold, hence we return a negative value *)
          if stp.repetition <> 0 then -i else i
        else helper (i + 2) stp)
      else (* Not enough moves to find a repetition *)
        0
    in
    (* We start at 4, as it is impossible to get a 3-fold repetition
       earlier than this. *)
    if end_idx >= 4 then helper 4 (Stdlib.Option.get previous.previous) else 0
  ;;

  type change =
    { piece : Types.piece
    ; src : Types.square
    ; placed : Types.piece
    ; dst : Types.square
    ; captured : Types.piece option
    ; capture_sq : Types.square
    ; castled_rook : (Types.piece * Types.square * Types.square) option
    }

  let[@inline] change_of_move ({ side_to_move = us; _ } as pos) m =
    let src = Types.move_src m in
    let dst = Types.move_dst m in
    let piece = piece_on_exn pos src in
    let captured = piece_on pos dst in
    let change =
      { piece; src; placed = piece; dst; captured; capture_sq = dst; castled_rook = None }
    in
    match Types.get_move_type m with
    | Types.NORMAL -> change
    | Types.PROMOTION ->
      { change with placed = Types.mk_piece us (Types.get_ppt m |> Stdlib.Option.get) }
    | Types.EN_PASSANT ->
      let capture_sq = square_behind us dst in
      { change with captured = piece_on pos capture_sq; capture_sq }
    | Types.CASTLING ->
      let rook_dst = castled_rook_sq us ~king:src ~rook:dst in
      { change with
        dst = castled_king_sq us ~king:src ~rook:dst
      ; captured = None
      ; castled_rook = Some (Types.mk_piece us Types.ROOK, dst, rook_dst)
      }
  ;;

  (* Pieces leave before any arrive, because the king and the rook can swap
     squares in Chess960. *)
  let fold_change change ~init ~remove ~add =
    let acc = remove init change.piece change.src in
    let acc =
      match change.captured with
      | Some piece -> remove acc piece change.capture_sq
      | None -> acc
    in
    match change.castled_rook with
    | None -> add acc change.placed change.dst
    | Some (rook, src, dst) ->
      let acc = add (remove acc rook src) change.placed change.dst in
      add acc rook dst
  ;;

  let toggle_change change ~init ~f = fold_change change ~init ~remove:f ~add:f
  let is_promotion { piece; placed; _ } = not (phys_equal piece placed)

  let[@inline] board_after board change =
    let board = Bytes.of_string board in
    fold_change
      change
      ~init:()
      ~remove:(fun () _ sq -> Bytes.set board (Types.square_to_enum sq) '\255')
      ~add:(fun () piece sq ->
        Bytes.set
          board
          (Types.square_to_enum sq)
          (Char.of_int_exn (Types.piece_to_enum piece)));
    Bytes.unsafe_to_string ~no_mutation_while_string_reachable:board
  ;;

  let[@inline] psq_score_after score change =
    fold_change
      change
      ~init:score
      ~remove:(fun score piece sq -> Score.Infix.(score - signed_psq_value piece sq))
      ~add:(fun score piece sq -> Score.Infix.(score + signed_psq_value piece sq))
  ;;

  let[@inline] non_pawn_material_after material change colour =
    let lost = Option.value_map change.captured ~default:0 ~f:(non_pawn_value colour) in
    let gained = if is_promotion change then non_pawn_value colour change.placed else 0 in
    material - lost + gained
  ;;

  (* The material key has one entry per piece on the board, numbered from zero. *)
  let[@inline] material_key_after key change ~count_after =
    let key =
      Option.fold change.captured ~init:key ~f:(fun key captured ->
        UInt64.logxor key (get_zobrist_psq_with_count captured (count_after captured)))
    in
    if is_promotion change
    then
      UInt64.logxor
        key
        (get_zobrist_psq_with_count change.placed (count_after change.placed - 1))
      |> UInt64.logxor
           (get_zobrist_psq_with_count change.piece (count_after change.piece))
    else key
  ;;

  let[@inline] ep_square_after us { piece; src; dst; _ } ~their_pawns =
    let is_double_push =
      is_pawn piece && Types.square_to_enum src lxor Types.square_to_enum dst = 16
    in
    if not is_double_push
    then None
    else (
      let skipped = square_behind us dst in
      Option.some_if
        (BB.overlaps (BB.pawn_attacks_bb_from_sq us skipped) their_pawns)
        skipped)
  ;;

  let[@inline] castling_rights_after rights masks { src; dst; _ } =
    let lost = masks.(Types.square_to_enum src) lor masks.(Types.square_to_enum dst) in
    rights land lnot lost
  ;;

  (* Makes a move, and saves all information necessary
     to a StateInfo object. The move is assumed to be legal. Pseudo-legal
     moves should be filtered out before this function is called. *)
  let do_move ({ st; side_to_move = us; _ } as pos) m gives_check =
    assert (Types.move_is_ok m);
    let them = Types.other_colour us in
    let change = change_of_move pos m in
    assert (Types.equal_colour us (Types.color_of_piece change.piece));
    assert (
      Option.for_all change.captured ~f:(fun captured ->
        Types.equal_colour them (Types.color_of_piece captured)
        && not (Types.equal_piece_type Types.KING (Types.type_of_piece captured))));
    let new_pos =
      { pos with
        board = board_after pos.board change
      ; by_type_bb = toggle_change change ~init:pos.by_type_bb ~f:toggle_piece_type
      ; by_colour_bb = toggle_change change ~init:pos.by_colour_bb ~f:toggle_piece_colour
      ; side_to_move = them
      ; game_ply = pos.game_ply + 1
      }
    in
    let ep_square =
      ep_square_after
        us
        change
        ~their_pawns:(pieces_of_colour_and_pt new_pos them Types.PAWN)
    in
    let castling_rights =
      castling_rights_after st.castling_rights pos.castling_rights_mask change
    in
    let key =
      toggle_change
        change
        ~init:(UInt64.logxor st.key zobrist_data.side)
        ~f:toggle_piece_key
    in
    let key = toggle_ep_key (toggle_ep_key key st.ep_square) ep_square in
    let key =
      toggle_castling_key (toggle_castling_key key st.castling_rights) castling_rights
    in
    let rule50 =
      if is_pawn change.piece || Option.is_some change.captured then 0 else st.rule50 + 1
    in
    let plies_from_null = st.plies_from_null + 1 in
    let checkers_bb =
      if gives_check
      then
        attackers_to_sq new_pos (square_of_pt_and_colour new_pos Types.KING them)
        |> BB.bb_and (pieces_of_colour new_pos us)
      else BB.empty
    in
    let new_pos =
      { new_pos with
        st =
          { material_key =
              material_key_after
                st.material_key
                change
                ~count_after:(count_by_piece new_pos)
          ; pawn_key = toggle_change change ~init:st.pawn_key ~f:toggle_pawn_key
          ; psq_score = psq_score_after st.psq_score change
          ; white_non_pawn_material =
              non_pawn_material_after st.white_non_pawn_material change Types.WHITE
          ; black_non_pawn_material =
              non_pawn_material_after st.black_non_pawn_material change Types.BLACK
          ; castling_rights
          ; rule50
          ; plies_from_null
          ; ep_square
          ; previous = Some st
          ; key
          ; checkers_bb
          ; captured_piece = change.captured
          ; repetition = get_repetition_info st ~key ~rule50 ~plies_from_null
          ; static_eval = Types.value_none
          ; white_pins = Null
          ; black_pins = Null
          ; check_squares = Null
          }
      }
    in
    assert (pos_is_ok new_pos);
    new_pos
  ;;

  (* Convenience function that does a move while also checking if it
     gives check *)
  let do_move' pos move = do_move pos move (gives_check pos move)

  let do_null_move ({ st; _ } as pos) =
    (* We can't do a null move when the player is in check *)
    assert (BB.bb_is_empty @@ checkers pos);
    let st =
      { st with
        key = toggle_ep_key (UInt64.logxor st.key zobrist_data.side) st.ep_square
      ; ep_square = None
      ; rule50 = st.rule50 + 1
      ; plies_from_null = 0
      ; repetition = 0
      ; previous = Some st
      ; static_eval = Types.value_none
      ; check_squares = Null
      }
    in
    let pos = { pos with st; side_to_move = Types.other_colour pos.side_to_move } in
    assert (pos_is_ok pos);
    pos
  ;;

  (* TODO: Could this be a null move? *)
  (*
   * Tests if the SEE (Static Exchange Evaluation)
   * value of move is greater or equal to the given threshold. We'll use an
   * algorithm similar to alpha-beta pruning with a null window.
   *)
  (* TODO: Unit test this *)
  let see_ge ({ side_to_move; _ } as pos) m threshold =
    let src = Types.move_src m in
    let dst = Types.move_dst m in
    let rec helper stm attackers occupied swap res =
      (* FIXME: Changing the colour here is weird, I should change it
         during the recursive call maybe? *)
      let stm = Types.other_colour stm in
      let them = Types.other_colour stm in
      (* Occupied contains all the pieces on the board, we make sure that
         the attackers contain only pieces that still exist. *)
      let attackers = BB.bb_and attackers occupied in
      let stm_attackers = BB.bb_and attackers (pieces_of_colour pos stm) in
      (* If stm has no more attackers then give up: stm loses *)
      if BB.bb_is_empty stm_attackers
      then res
      else (
        (* Don't allow pinned pieces to attack as long as there are
           pinners on their original square. *)
        let stm_attackers =
          if BB.bb_not_zero (pinners pos them |> BB.bb_and occupied)
          then BB.bb_and stm_attackers (BB.bb_not @@ blockers_for_king pos stm)
          else stm_attackers
        in
        (* Check again if there are any attackers left *)
        (* TODO: Can I combine the two checks? Try this after adding unit
           tests *)
        if BB.bb_is_empty stm_attackers
        then res
        else (
          (* Flip the result since the stm still has attackers, in the
             recursive call if the other side has no more pieces, then this
             shall be the final result. *)
          let res = res lxor 1 in
          (* FIXME: HMM maybe it would be nice to refactor these so that we don't
             need to generate all the attackers in one go since we might not
             require all of them. *)
          let pawn_attackers = BB.bb_and stm_attackers (pieces_of_pt pos Types.PAWN) in
          let knight_attackers =
            BB.bb_and stm_attackers (pieces_of_pt pos Types.KNIGHT)
          in
          let bishop_attackers =
            BB.bb_and stm_attackers (pieces_of_pt pos Types.BISHOP)
          in
          let rook_attackers = BB.bb_and stm_attackers (pieces_of_pt pos Types.ROOK) in
          let queen_attackers = BB.bb_and stm_attackers (pieces_of_pt pos Types.QUEEN) in
          (* Locate and remove the next least valuable attacker, and add to
             the bitboard 'attackers' any X-ray attackers behind it. *)
          if BB.bb_not_zero pawn_attackers
          then (
            let swap = Types.pawn_value - swap in
            (* If giving up the least valuable piece isn't good enough, then
               nothing will be. The same logic applies in the other branches
               too. *)
            if swap < res
            then res
            else (
              let occupied = BB.bb_xor occupied (BB.lsb pawn_attackers) in
              (* Since pawns attack like bishops, them moving could
                 unleash other attackers that attack diagonally. *)
              let attackers =
                BB.bb_or
                  attackers
                  (BB.attacks_bb_occupied Types.BISHOP dst occupied
                   |> BB.bb_and (bishop_sliders pos))
              in
              helper stm attackers occupied swap res))
          else if BB.bb_not_zero knight_attackers
          then (
            let swap = Types.knight_value - swap in
            if swap < res
            then res
            else (
              let occupied = BB.bb_xor occupied (BB.lsb knight_attackers) in
              (* By moving a knight, this will not unleash more attackers
                 on the destination square. *)
              helper stm attackers occupied swap res))
          else if BB.bb_not_zero bishop_attackers
          then (
            let swap = Types.bishop_value - swap in
            if swap < res
            then res
            else (
              let occupied = BB.bb_xor occupied (BB.lsb bishop_attackers) in
              let attackers =
                BB.bb_or
                  attackers
                  (BB.attacks_bb_occupied Types.BISHOP dst occupied
                   |> BB.bb_and (bishop_sliders pos))
              in
              helper stm attackers occupied swap res))
          else if BB.bb_not_zero rook_attackers
          then (
            let swap = Types.rook_value - swap in
            if swap < res
            then res
            else (
              let occupied = BB.bb_xor occupied (BB.lsb rook_attackers) in
              let attackers =
                BB.bb_or
                  attackers
                  (BB.attacks_bb_occupied Types.ROOK dst occupied
                   |> BB.bb_and (rook_sliders pos))
              in
              helper stm attackers occupied swap res))
          else if BB.bb_not_zero queen_attackers
          then (
            let swap = Types.queen_value - swap in
            if swap < res
            then res
            else (
              let occupied = BB.bb_xor occupied (BB.lsb queen_attackers) in
              let attackers =
                BB.bb_or
                  attackers
                  (BB.attacks_bb_occupied Types.ROOK dst occupied
                   |> BB.bb_and (rook_sliders pos))
                |> BB.bb_or
                     (BB.attacks_bb_occupied Types.BISHOP dst occupied
                      |> BB.bb_and (bishop_sliders pos))
              in
              helper stm attackers occupied swap res))
          else if
            (* KING:
               If we "capture" with the king but the opponent still has attackers,
               reverse the result. *)
            BB.bb_not_zero (BB.bb_and attackers @@ BB.bb_not (pieces_of_colour pos stm))
          then res lxor 1
          else res))
    in
    assert (Types.move_is_ok m);
    (* Only deal with normal moves, assume others pass a simple SEE, i.e.
       we do a test with 0 as the value *)
    if not @@ Types.equal_move_type Types.NORMAL @@ Types.get_move_type m
    then Types.value_zero >= threshold
    else (
      (* Value of winning the destination piece *)
      let dst_piece_value =
        match piece_on pos dst with
        | Some p -> Types.piece_value p
        | None -> 0
      in
      let swap = dst_piece_value - threshold in
      (* If taking it for free isn't good enough, then nothing will be *)
      if swap < 0
      then false
      else (
        let swap = (Types.piece_value @@ piece_on_exn pos src) - swap in
        (* If trading our piece for the target is good enough, then we
           don't have to look any further (since we won't be obliged to capture
           back if this piece gets taken) *)
        if swap <= 0
        then true
        else (
          assert (
            Types.equal_colour side_to_move
            @@ Types.color_of_piece
            @@ piece_on_exn pos src);
          (* Occupancy after exchanging once
             xoring `dst` is important for pinned piece logic *)
          let occupied = pieces pos |> BB.sq_xor_bb src |> BB.sq_xor_bb dst in
          let attackers = attackers_to_occupied pos dst occupied in
          (* Convert the int to bool *)
          helper side_to_move attackers occupied swap 1 <> 0)))
  ;;

  let is_threefold_repetition { st = { repetition; _ }; _ } = repetition < 0
  let dark_squares = BB.box (UInt64.unbox (UInt64.of_int64 0xaa55aa55aa55aa55L))
  let light_squares = BB.bb_not dark_squares

  let has_dead_material { by_type_bb = { pawns; knights; bishops; rooks; queens; _ }; _ } =
    BB.bb_is_empty pawns
    && BB.bb_is_empty (BB.bb_or rooks queens)
    && ((not (BB.more_than_one (BB.bb_or knights bishops)))
        || (BB.bb_is_empty knights
            && (BB.bb_is_empty (BB.bb_and bishops dark_squares)
                || BB.bb_is_empty (BB.bb_and bishops light_squares))))
  ;;

  (*
   * Tests for draws by dead material, the 50-move rule, or repetition.
   * It does not detect stalemates.
   *)
  (* `ply` is the search distance from the root, used to distinguish
     repetitions inside the current search from those before it. *)
  let is_draw ({ st = { rule50; repetition; _ }; _ } as pos) ply =
    (* 50-move rule *)
    (* TODO: Check that move list is not empty*)
    (rule50 > 99 && (BB.bb_is_empty @@ checkers pos))
    (* Return a draw score if a position repeats once earlier but strictly
          after the root, or repeats twice before or at the root. *)
    (* Note that negative values represent 3-fold repetitions, and 0 means
          that there was no repetition at all *)
    || (repetition <> 0 && repetition < ply)
    || has_dead_material pos
  ;;

  (* Tests if the position has a move which draws by repetition,
     or an earlier position has a move that directly reaches the current position. *)
  (* `ply` is the search distance from the root, used to distinguish
     a cycle reached in this search from one that predates the root. *)
  let has_game_cycle
        ({ st = { rule50; plies_from_null; key = original_key; previous; _ }
         ; side_to_move
         ; _
         } as pos)
        ply
    =
    let end_idx = Int.min rule50 plies_from_null in
    if end_idx < 3
    then false
    else (
      let all_pieces = pieces pos in
      let rec loop i stp =
        if i <= end_idx
        then (
          let stp = Stdlib.Option.get @@ (Stdlib.Option.get stp.previous).previous in
          (* The key of the move that would bring us from stp's position
             to the current position *)
          let move_key = UInt64.logxor original_key stp.key in
          (* To see if the above move is a valid reversible move, look for it
             in the cuckoo table. See if either H1 or H2 gives us the right hash. *)
          let cuckoo_idx =
            if UInt64.equal move_key (Array.get cuckoo @@ h1 move_key)
            then Some (h1 move_key)
            else if UInt64.equal move_key (Array.get cuckoo @@ h2 move_key)
            then Some (h2 move_key)
            else None
          in
          match cuckoo_idx with
          | Some j ->
            let move = Array.get cuckoo_move j in
            let s1 = Types.move_src move in
            let s2 = Types.move_dst move in
            (* Check that the move is actually possible, i.e there are no obstacles
                 between s1 and s2.
                 NOTE: `between_bb` includes the second sq, that's why we xor `s2` *)
            if
              BB.bb_is_empty
                (BB.between_bb s1 s2 |> BB.sq_xor_bb s2 |> BB.bb_and all_pieces)
            then
              (* Did this move occur after the root? *)
              if ply > i
              then true
              else if
                (* For nodes before or at the root, check that the move is a
                     repetition rather than a move to the current position.
                     In the cuckoo table, both moves Rc1c5 and Rc5c1 are stored
                     in the same location, so we have to select which square to
                     check.
                     For repetitions before or at the root, require one more
                     repetition by checking if the move was already repeated
                     previously. *)
                (Types.equal_colour side_to_move
                 @@ Types.color_of_piece
                      (piece_on_exn pos (if is_empty pos s1 then s2 else s1)))
                && stp.repetition <> 0
              then true
              else loop (i + 2) stp
            else failwith "TODO"
          | None -> loop (i + 2) stp)
        else false
      in
      loop 3 (Stdlib.Option.get previous))
  ;;

  (* Make empty position *)
  let mk () =
    { board = String.make 64 '\255'
    ; by_type_bb = no_pieces
    ; by_colour_bb = no_colours
    ; castling_rights_mask = Array.create ~len:64 0
    ; castling_rook_square = Map.empty (module CastlingRightCmp)
    ; castling_path = Map.empty (module CastlingRightCmp)
    ; game_ply = 0
    ; side_to_move = Types.WHITE
    ; chess960 = false
    ; st = new_st ()
    }
  ;;

  (*
     *    A FEN string defines a particular position using only the ASCII character set.
   *
   *    A FEN string contains six fields separated by a space. The fields are:
   *
   *    1) Piece placement (from white's perspective). Each rank is described, starting
   *       with rank 8 and ending with rank 1. Within each rank, the contents of each
   *       square are described from file A through file H. Following the Standard
   *       Algebraic Notation (SAN), each piece is identified by a single letter taken
   *       from the standard English names. White pieces are designated using upper-case
   *       letters ("PNBRQK") whilst Black uses lowercase ("pnbrqk"). Blank squares are
   *       noted using digits 1 through 8 (the number of blank squares), and "/"
   *       separates ranks.
   *
   *    2) Active color. "w" means white moves next, "b" means black.
   *
   *    3) Castling availability. If neither side can castle, this is "-". Otherwise,
   *       this has one or more letters: "K" (White can castle kingside), "Q" (White
   *       can castle queenside), "k" (Black can castle kingside), and/or "q" (Black
   *       can castle queenside).
   *
   *    4) En passant target square (in algebraic notation). If there's no en passant
   *       target square, this is "-". If a pawn has just made a 2-square move, this
   *       is the position "behind" the pawn. Following X-FEN standard, this is recorded
   *       only if there is a pawn in position to make an en passant capture, and if
   *       there really is a pawn that might have advanced two squares.
   *
   *    5) Halfmove clock. This is the number of halfmoves since the last pawn advance
   *       or capture. This is used to determine if a draw can be claimed under the
   *       fifty-move rule.
   *
   *    6) Fullmove number. The number of the full move. It starts at 1, and is
   *       incremented after Black's move.
   *
  *)
  let from_fen ?(chess960 = false) fen_str =
    (* Helpers *)
    let char_to_piece = function
      | 'P' -> Some Types.W_PAWN
      | 'N' -> Some Types.W_KNIGHT
      | 'B' -> Some Types.W_BISHOP
      | 'R' -> Some Types.W_ROOK
      | 'Q' -> Some Types.W_QUEEN
      | 'K' -> Some Types.W_KING
      | 'p' -> Some Types.B_PAWN
      | 'n' -> Some Types.B_KNIGHT
      | 'b' -> Some Types.B_BISHOP
      | 'r' -> Some Types.B_ROOK
      | 'q' -> Some Types.B_QUEEN
      | 'k' -> Some Types.B_KING
      | _ -> None
    in
    let parse_board board =
      let rec scan pos rank file i =
        if i = String.length board
        then
          if
            rank = 0
            && file = 8
            && count_by_piece pos Types.W_KING = 1
            && count_by_piece pos Types.B_KING = 1
          then Ok pos
          else Error "Invalid FEN board"
        else (
          match board.[i] with
          | '/' when file = 8 && rank > 0 -> scan pos (rank - 1) 0 (i + 1)
          | '1' .. '8' as n ->
            scan pos rank (file + Char.to_int n - Char.to_int '0') (i + 1)
          | ch ->
            (match char_to_piece ch with
             | Some piece when file < 8 ->
               let sq = Types.square_of_enum ((rank * 8) + file) |> Option.value_exn in
               scan (put_piece pos piece sq) rank (file + 1) (i + 1)
             | _ -> Error "Invalid FEN placement"))
      in
      scan (mk ()) 7 0 0
    in
    let fields = Utils.words fen_str in
    let valid_castling s =
      String.equal s "-"
      || String.for_all s ~f:(fun c -> String.mem "KQkqABCDEFGHabcdefgh" c)
    in
    let valid_ep s =
      String.equal s "-"
      || (String.length s = 2 && String.mem "abcdefgh" s.[0] && String.mem "36" s.[1])
    in
    let number s =
      if String.for_all s ~f:Char.is_digit then Int.of_string_opt s else None
    in
    match fields with
    | board
      :: (("w" | "b") as colour_string)
      :: castling_string
      :: ep_square_string
      :: clocks
      when valid_castling castling_string && valid_ep ep_square_string ->
      let open Result.Let_syntax in
      let%bind rule50, fullmove =
        match List.map clocks ~f:number with
        | [] -> Ok (0, 1)
        | [ Some rule50 ] -> Ok (rule50, 1)
        | [ Some rule50; Some n ] when n <= Int.max_value / 2 -> Ok (rule50, n)
        | _ -> Error "Invalid FEN clocks"
      in
      let%bind pos = parse_board board in
      let bottom_squares = Types.sqs_of_rank RANK_1 in
      (* 2. Active colour *)
      let side_to_move =
        if String.equal colour_string "w" then Types.WHITE else Types.BLACK
      in
      (* 3. Castling availability. Compatible with 3 standards: Normal FEN standard,
         Shredder-FEN that uses the letters of the columns on which the rooks began
         the game instead of KQkq and also X-FEN standard that, in case of Chess960,
         if an inner rook is associated with the castling right, the castling tag is
         replaced by the file letter of the involved rook, as for the Shredder-FEN. *)
      let pos =
        List.fold
          (String.to_list castling_string)
          ~init:{ pos with side_to_move }
          ~f:(fun pos ch ->
            let colour = if Char.is_lowercase ch then Types.BLACK else Types.WHITE in
            let rook = Types.mk_piece colour Types.ROOK in
            let rsq =
              match Stdlib.Char.uppercase_ascii ch with
              | 'K' ->
                (* Go right to left *)
                List.fold_until
                  (List.rev bottom_squares)
                  ~init:None
                  ~finish:(fun _ -> None)
                  ~f:(fun acc sq ->
                    let rsq = Types.relative_sq colour sq in
                    match piece_on pos rsq with
                    | Some piece when Types.equal_piece piece rook -> Stop (Some rsq)
                    | _ -> Continue acc)
              | 'Q' ->
                (* Go left to right *)
                List.fold_until
                  bottom_squares
                  ~init:None
                  ~finish:(fun _ -> None)
                  ~f:(fun acc sq ->
                    let rsq = Types.relative_sq colour sq in
                    match piece_on pos rsq with
                    | Some piece when Types.equal_piece piece rook -> Stop (Some rsq)
                    | _ -> Continue acc)
              | 'A' .. 'H' as ch ->
                Some
                  (Types.mk_square
                     ~file:
                       (Stdlib.Option.get
                        @@ Types.file_of_enum (Stdlib.Char.code ch - Stdlib.Char.code 'A')
                       )
                     ~rank:(Types.relative_rank colour Types.RANK_1))
              | _ -> None
            in
            match rsq with
            | Some rsq -> set_castling_right pos colour rsq
            | None -> pos)
      in
      let pos =
        (* 4. En passant square.
           Ignore if square is invalid or not on side to move relative rank 6. *)
        match String.to_list ep_square_string with
        | [ '-' ] -> pos
        | [ col; row ] ->
          (match col, row, pos.side_to_move with
           | 'a' .. 'h', '6', WHITE | 'a' .. 'h', '3', BLACK ->
             let ep_square =
               Types.mk_square
                 ~file:
                   (Stdlib.Char.code col - Stdlib.Char.code 'a'
                    |> Types.file_of_enum
                    |> Stdlib.Option.get)
                 ~rank:
                   (Stdlib.Char.code row - Stdlib.Char.code '1'
                    |> Types.rank_of_enum
                    |> Stdlib.Option.get)
             in
             (* En passant square will be considered only if
                   a) side to move have a pawn threatening epSquare
                   b) there is an enemy pawn in front of epSquare
                   c) there is no piece on epSquare or behind epSquare *)
             let other_side_to_move = Types.other_colour pos.side_to_move in
             let attackers =
               BB.bb_and
                 (BB.pawn_attacks_bb other_side_to_move (BB.square_bb ep_square))
                 (pieces_of_colour_and_pt pos pos.side_to_move PAWN)
             in
             let ep_square_front =
               BB.bb_and
                 (pieces_of_colour_and_pt pos other_side_to_move PAWN)
                 (Types.sq_plus_dir
                    ep_square
                    (Types.pawn_push_direction other_side_to_move)
                  |> Stdlib.Option.get
                  |> BB.square_bb)
             in
             let ep_square_on_behind =
               BB.bb_and
                 (pieces pos)
                 (Types.sq_plus_dir ep_square (Types.pawn_push_direction pos.side_to_move)
                  |> Stdlib.Option.get
                  |> BB.square_bb
                  |> BB.sq_or_bb ep_square)
             in
             let pos =
               if
                 BB.bb_not_zero attackers
                 && BB.bb_not_zero ep_square_front
                 && BB.bb_is_empty ep_square_on_behind
               then { pos with st = { pos.st with ep_square = Some ep_square } }
               else pos
             in
             pos
           | _ -> pos)
        | _ -> assert false
      in
      let game_ply =
        Int.max (2 * (fullmove - 1)) 0
        + Bool.to_int (Types.equal_colour side_to_move BLACK)
      in
      let pos = set_state { pos with game_ply; chess960; st = { pos.st with rule50 } } in
      assert (pos_is_ok pos);
      Ok pos
    | _ -> Error "Invalid FEN format"
  ;;

  let from_start_pos =
    from_fen "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    |> Stdlib.Result.get_ok
  ;;

  let is_in_check pos = BB.bb_not_zero @@ checkers pos
end

(* TODO: Might want to add more tests, just to be sure. *)
let%test_unit "load_start_position_fen" =
  let fen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1" in
  match Position.from_fen ~chess960:false fen with
  | Ok pos -> assert (Position.pos_is_ok pos)
  | Error _ -> assert false
;;
