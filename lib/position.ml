open Base
open Bitboard
open Types
module UInt64 = U64.UInt64
module BB = Bitboard

module Position = struct
  type key = UInt64.t

  type by_colour =
    { white : int64_u
    ; black : int64_u
    }

  let no_colours = { white = #0L; black = #0L }

  let by_colour b = function
    | Types.WHITE -> BB.box b.white
    | Types.BLACK -> BB.box b.black
  ;;

  let[@inline] toggle bb sq = BB.unbox (BB.bb_xor_sq (BB.box bb) sq)

  let toggle_piece_colour b piece sq =
    match Types.color_of_piece piece with
    | Types.WHITE -> { b with white = toggle b.white sq }
    | Types.BLACK -> { b with black = toggle b.black sq }
  ;;

  type by_type =
    { pawns : int64_u
    ; knights : int64_u
    ; bishops : int64_u
    ; rooks : int64_u
    ; queens : int64_u
    ; kings : int64_u
    }

  let no_pieces =
    { pawns = #0L; knights = #0L; bishops = #0L; rooks = #0L; queens = #0L; kings = #0L }
  ;;

  let by_type b = function
    | Types.PAWN -> BB.box b.pawns
    | Types.KNIGHT -> BB.box b.knights
    | Types.BISHOP -> BB.box b.bishops
    | Types.ROOK -> BB.box b.rooks
    | Types.QUEEN -> BB.box b.queens
    | Types.KING -> BB.box b.kings
  ;;

  let toggle_piece_type b piece sq =
    match Types.type_of_piece piece with
    | Types.PAWN -> { b with pawns = toggle b.pawns sq }
    | Types.KNIGHT -> { b with knights = toggle b.knights sq }
    | Types.BISHOP -> { b with bishops = toggle b.bishops sq }
    | Types.ROOK -> { b with rooks = toggle b.rooks sq }
    | Types.QUEEN -> { b with queens = toggle b.queens sq }
    | Types.KING -> { b with kings = toggle b.kings sq }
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

  let no_piece = '\255'

  (* A board always has 64 bytes, so no square is out of range. *)
  let piece_code board sq = String.unsafe_get board (Types.square_to_enum sq)
  let piece_at board sq = Types.piece_of_enum (Char.to_int (piece_code board sq))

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

  let piece_on_exn { board; _ } sq =
    Types.piece_of_enum_exn (Char.to_int (piece_code board sq))
  ;;

  let is_empty { board; _ } sq = Char.equal (piece_code board sq) no_piece
  let moved_piece pos m = piece_on pos @@ Types.move_src m
  let moved_piece_exn pos m = piece_on_exn pos @@ Types.move_src m
  let pieces_of_pt { by_type_bb; _ } pt = by_type by_type_bb pt

  let rook_sliders pos =
    BB.bb_or (pieces_of_pt pos Types.ROOK) (pieces_of_pt pos Types.QUEEN)
  ;;

  let bishop_sliders pos =
    BB.bb_or (pieces_of_pt pos Types.BISHOP) (pieces_of_pt pos Types.QUEEN)
  ;;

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
    { psq : Int64_table.t
    ; en_passant : Int64_table.t
    ; castling : Int64_table.t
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
    let psq = Int64_table.create_matrix ~rows:(List.length Types.all_pieces) in
    let en_passant = Int64_table.create (List.length Types.all_files) in
    let castling = Int64_table.create Types.castling_right_num_combinations in
    let side = gen_uint64 () in
    let no_pawns = gen_uint64 () in
    List.iter
      (List.cartesian_product Types.all_pieces Types.all_squares)
      ~f:(fun (piece, sq) ->
        Int64_table.matrix_set
          psq
          (Types.piece_to_enum piece)
          (Types.square_to_enum sq)
          (gen_uint64 ()));
    List.iter Types.all_files ~f:(fun file ->
      Int64_table.set en_passant (Types.file_to_enum file) (gen_uint64 ()));
    List.iter
      Utils.(0 -- (Types.castling_right_num_combinations - 1))
      ~f:(fun i -> Int64_table.set castling i (gen_uint64 ()));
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
                     Int64_table.matrix_get psq piece_enum s1_enum
                     lxor Int64_table.matrix_get psq piece_enum s2_enum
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
    Int64_table.matrix_get
      zobrist_data.psq
      (Types.piece_to_enum piece)
      (Types.square_to_enum sq)
  ;;

  let get_zobrist_psq_with_count piece count =
    Int64_table.matrix_get zobrist_data.psq (Types.piece_to_enum piece) count
  ;;

  let get_zobrist_ep sq =
    Int64_table.get zobrist_data.en_passant (Types.file_of_sq sq |> Types.file_to_enum)
  ;;

  let toggle_piece_key key piece sq = UInt64.logxor key (get_zobrist_psq piece sq)

  let toggle_ep_key key ep_square =
    Option.fold ep_square ~init:key ~f:(fun key sq ->
      UInt64.logxor key (get_zobrist_ep sq))
  ;;

  let toggle_castling_key key rights =
    UInt64.logxor key (Int64_table.get zobrist_data.castling rights)
  ;;

  (* A guess at the key after a move, for prefetching only, where a wrong key
     costs little. It is wrong after castling, promotion, en passant, moves that
     change the castling rights or the en passant square, and pawn pushes late in
     the rule50 count. *)
  let prefetch_key ({ st; _ } as pos) m =
    let dst = Types.move_dst m in
    let piece = moved_piece_exn pos m in
    let key = UInt64.logxor st.key zobrist_data.side in
    let key = toggle_piece_key key piece (Types.move_src m) in
    let key = toggle_piece_key key piece dst in
    match piece_on pos dst with
    | Some captured -> toggle_piece_key key captured dst
    | None -> adjust_key50 pos true key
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
    { pawns = BB.unbox (BB.pawn_attacks_bb_from_sq enemy_colour king_sq)
    ; knights = BB.unbox (BB.attacks_bb Types.KNIGHT king_sq)
    ; bishops = BB.unbox bishop_attacks
    ; rooks = BB.unbox rook_attacks
    ; queens = BB.unbox (BB.bb_or bishop_attacks rook_attacks)
    ; kings = BB.unbox BB.empty
    }
  ;;

  (* Get squares from which we would check the enemy king *)
  let[@inline] check_squares ({ st; _ } as pos) pt =
    let squares =
      match st.check_squares with
      | This squares -> squares
      | Null ->
        let squares = find_check_squares pos in
        st.check_squares <- This squares;
        squares
    in
    by_type squares pt
  ;;

  (* The inline hints in this file avoid boxing 64-bit results. Without them,
     the search runs about 4% more instructions. *)
  let[@inline] slider_attackers pos sq occupied =
    BB.Infix.(
      (BB.attacks_bb_occupied Types.ROOK sq occupied & rook_sliders pos)
      || (BB.attacks_bb_occupied Types.BISHOP sq occupied & bishop_sliders pos))
  ;;

  let attackers_to_occupied pos sq occupied =
    let pawns colour = pieces_of_colour_and_pt pos colour Types.PAWN in
    let pieces = pieces_of_pt pos in
    BB.Infix.(
      (BB.pawn_attacks_bb_from_sq Types.BLACK sq & pawns Types.WHITE)
      || (BB.pawn_attacks_bb_from_sq Types.WHITE sq & pawns Types.BLACK)
      || (BB.attacks_bb Types.KNIGHT sq & pieces Types.KNIGHT)
      || slider_attackers pos sq occupied
      || (BB.attacks_bb Types.KING sq & pieces Types.KING))
  ;;

  let attackers_to_sq pos sq = attackers_to_occupied pos sq (pieces pos)

  let is_attacked pos sq ~occupied ~by =
    BB.overlaps (attackers_to_occupied pos sq occupied) (pieces_of_colour pos by)
  ;;

  let square_behind colour sq = Types.sq_sub_dir_exn sq (Types.pawn_push_direction colour)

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
              Score.add score (Psqt.signed_value piece sq))
        ; checkers_bb =
            BB.bb_and
              (attackers_to_sq pos (square_of_pt_and_colour pos Types.KING us))
              (pieces_of_colour pos (Types.other_colour us))
        ; white_non_pawn_material = non_pawn_material Types.WHITE
        ; black_non_pawn_material = non_pawn_material Types.BLACK
        }
    }
  ;;

  (* Capturing en passant removes two pawns from the same rank, so it can open
     a line that neither pawn was blocking alone. *)
  let en_passant_exposes ({ side_to_move = us; _ } as pos) m king_sq ~to_ =
    let dst = Types.move_dst m in
    let occupied =
      pieces pos
      |> BB.sq_xor_bb (Types.move_src m)
      |> BB.sq_xor_bb (square_behind us dst)
      |> BB.sq_or_bb dst
    in
    BB.overlaps (slider_attackers pos king_sq occupied) (pieces_of_colour pos to_)
  ;;

  let is_castling_path_safe ({ side_to_move = us; _ } as pos) ~king ~rook =
    let dst = castled_king_sq us ~king ~rook in
    let towards_king =
      if Types.compare_square dst king > 0 then Types.WEST else Types.EAST
    in
    let rec is_safe sq =
      Types.equal_square sq king
      || ((not (is_attacked pos sq ~occupied:(pieces pos) ~by:(Types.other_colour us)))
          && is_safe (Types.sq_plus_dir sq towards_king |> Stdlib.Option.get))
    in
    is_safe dst
  ;;

  let legal ({ side_to_move = us; chess960; _ } as pos) m =
    assert (Types.move_is_ok m);
    assert (Types.equal_colour us @@ Types.color_of_piece @@ moved_piece_exn pos m);
    let src = Types.move_src m in
    let dst = Types.move_dst m in
    let them = Types.other_colour us in
    let king_sq = square_of_pt_and_colour pos Types.KING us in
    match Types.get_move_type m with
    | Types.EN_PASSANT ->
      assert (Option.equal Types.equal_square (ep_square pos) (Some dst));
      not (en_passant_exposes pos m king_sq ~to_:them)
    | Types.CASTLING ->
      (* In Chess960, the rook could be shielding the king from a sideways
         attack, e.g. by an enemy queen on A1 when the rook is on B1. *)
      let rook_is_shield () = chess960 && BB.contains (blockers_for_king pos us) dst in
      is_castling_path_safe pos ~king:src ~rook:dst && not (rook_is_shield ())
    | (Types.NORMAL | Types.PROMOTION) when Types.equal_square src king_sq ->
      not (is_attacked pos dst ~occupied:(BB.bb_xor_sq (pieces pos) src) ~by:them)
    | Types.NORMAL | Types.PROMOTION ->
      let is_pinned = BB.contains (blockers_for_king pos us) src in
      (not is_pinned) || BB.aligned src dst king_sq
  ;;

  let pawn_can_reach ({ side_to_move = us; _ } as pos) ~src ~dst =
    let push = Types.pawn_push_direction us in
    let is_dst = Option.exists ~f:(Types.equal_square dst) in
    let is_capture () =
      BB.contains (BB.pawn_attacks_bb_from_sq us src) dst
      && BB.contains (pieces_of_colour pos (Types.other_colour us)) dst
    in
    let is_single_push () = is_dst (Types.sq_plus_dir src push) in
    let is_double_push () =
      is_dst (Types.sq_plus_dir_twice src push)
      && Types.equal_rank Types.RANK_2 (Types.relative_rank_of_sq us src)
      && is_empty pos (square_behind us dst)
    in
    is_capture () || (is_empty pos dst && (is_single_push () || is_double_push ()))
  ;;

  let evades_check ({ side_to_move = us; _ } as pos) pt ~src ~dst =
    let checkers = checkers pos in
    if BB.bb_is_empty checkers
    then true
    else if Types.equal_piece_type Types.KING pt
    then
      not
        (is_attacked
           pos
           dst
           ~occupied:(BB.bb_xor_sq (pieces pos) src)
           ~by:(Types.other_colour us))
    else
      (not (BB.more_than_one checkers))
      &&
      let king_sq = square_of_pt_and_colour pos Types.KING us in
      BB.contains (BB.between_bb king_sq (BB.bb_to_square checkers)) dst
  ;;

  (* Takes a random move and tests whether the move is
     pseudo-legal. It is used to validate moves from TT that can be corrupted
     due to SMP concurrent access or hash position key aliasing. *)
  let pseudo_legal ({ side_to_move = us; _ } as pos) m =
    let src = Types.move_src m in
    let dst = Types.move_dst m in
    match piece_on pos src with
    | None -> false
    | Some piece when not (Types.equal_colour us (Types.color_of_piece piece)) -> false
    | Some piece ->
      let pt = Types.type_of_piece piece in
      (match pt, Types.get_move_type m with
       | Types.PAWN, (Types.NORMAL | Types.PROMOTION) ->
         let on_backrank = BB.contains (BB.bb_or BB.rank_1 BB.rank_8) dst in
         Bool.equal on_backrank (Types.is_promotion m)
         && pawn_can_reach pos ~src ~dst
         && evades_check pos pt ~src ~dst
       | Types.PAWN, Types.EN_PASSANT ->
         Option.exists (ep_square pos) ~f:(Types.equal_square dst)
         && BB.contains (BB.pawn_attacks_bb_from_sq us src) dst
         && legal pos m
       | Types.KING, Types.CASTLING ->
         let is_kingside = Types.compare_square dst src > 0 in
         let right = Types.mk_castling_right ~color:us ~is_kingside in
         can_castle pos right
         && Option.exists (castling_rook_square pos right) ~f:(Types.equal_square dst)
         && (not (castling_impeded pos right))
         && BB.bb_is_empty (checkers pos)
       | _, Types.NORMAL ->
         (not (BB.contains (pieces_of_colour pos us) dst))
         && BB.contains (BB.attacks_bb_occupied pt src (pieces pos)) dst
         && evades_check pos pt ~src ~dst
       | _, (Types.PROMOTION | Types.EN_PASSANT | Types.CASTLING) -> false)
  ;;

  (* Tests whether a pseudo-legal move gives a check *)
  let gives_check ({ side_to_move = us; _ } as pos) m =
    assert (Types.move_is_ok m);
    assert (Types.equal_colour us @@ Types.color_of_piece @@ moved_piece_exn pos m);
    let src = Types.move_src m in
    let dst = Types.move_dst m in
    let pt = Types.type_of_piece (moved_piece_exn pos m) in
    let move_type = Types.get_move_type m in
    let them = Types.other_colour us in
    let their_king_sq = square_of_pt_and_colour pos Types.KING them in
    let checks_from pt sq = BB.contains (check_squares pos pt) sq in
    if checks_from pt dst
    then true
    else if BB.contains (blockers_for_king pos them) src
    then
      (* A king that shields the other king stands on its rank, in front of the
         rook it castles with, so castling always uncovers the check. *)
      (not (BB.aligned src dst their_king_sq))
      || Types.equal_move_type Types.CASTLING move_type
    else (
      match move_type with
      | Types.NORMAL -> false
      | Types.PROMOTION ->
        let promoted = Types.get_ppt m |> Stdlib.Option.get in
        let occupied = BB.bb_xor_sq (pieces pos) src in
        BB.contains (BB.attacks_bb_occupied promoted dst occupied) their_king_sq
      | Types.EN_PASSANT -> en_passant_exposes pos m their_king_sq ~to_:us
      | Types.CASTLING -> checks_from Types.ROOK (castled_rook_sq us ~king:src ~rook:dst))
  ;;

  let pos_is_ok ({ side_to_move; _ } as pos) =
    let king_stands colour =
      Types.equal_piece
        (Types.mk_piece colour Types.KING)
        (piece_on_exn pos (square_of_pt_and_colour pos Types.KING colour))
    in
    king_stands Types.WHITE
    && king_stands Types.BLACK
    && Option.for_all (ep_square pos) ~f:(fun sq ->
      Types.equal_rank Types.RANK_6 (Types.relative_rank_of_sq side_to_move sq))
  ;;

  (* The search relies on both rules. A king that can be captured would leave the
     board, and a pawn on the last rank would step off it. *)
  let is_playable ({ side_to_move; _ } as pos) =
    let their_king_sq =
      square_of_pt_and_colour pos Types.KING (Types.other_colour side_to_move)
    in
    (not (is_attacked pos their_king_sq ~occupied:(pieces pos) ~by:side_to_move))
    && not (BB.overlaps (pieces_of_pt pos Types.PAWN) (BB.bb_or BB.rank_1 BB.rank_8))
  ;;

  (* Performs some consistency checks for the position object
     and raise an assert if something wrong is detected.
     This is meant to be helpful when debugging. *)
  let assert_consistent ({ board; castling_rights_mask = masks; _ } as pos) =
    let white = pieces_of_colour pos Types.WHITE in
    let black = pieces_of_colour pos Types.BLACK in
    assert (pos_is_ok pos);
    assert (is_playable pos);
    assert (count_by_piece pos Types.W_KING = 1 && count_by_piece pos Types.B_KING = 1);
    assert (count_by_piece pos Types.W_PAWN <= 8 && count_by_piece pos Types.B_PAWN <= 8);
    assert (BB.popcount white <= 16 && BB.popcount black <= 16);
    assert (not (BB.overlaps white black));
    assert (BB.equal (BB.bb_or white black) (pieces pos));
    assert (
      List.sum
        (module Int)
        Types.all_piece_types
        ~f:(fun pt -> BB.popcount (pieces_of_pt pos pt))
      = BB.popcount (pieces pos));
    List.iter Types.all_pieces ~f:(fun piece ->
      let on_board =
        String.count board ~f:(fun ch -> Char.to_int ch = Types.piece_to_enum piece)
      in
      assert (on_board = count_by_piece pos piece));
    List.iter
      Types.[ WHITE; BLACK ]
      ~f:(fun colour ->
        let king_sq = square_of_pt_and_colour pos Types.KING colour in
        Types.castling_rights_for_colour colour
        |> List.filter ~f:(can_castle pos)
        |> List.iter ~f:(fun right ->
          let right_bit = Types.castling_right_to_enum right in
          let rook_sq = castling_rook_square pos right |> Stdlib.Option.get in
          assert (
            Types.equal_piece
              (Types.mk_piece colour Types.ROOK)
              (piece_on_exn pos rook_sq));
          assert (masks.(Types.square_to_enum rook_sq) = right_bit);
          assert (masks.(Types.square_to_enum king_sq) land right_bit <> 0)))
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
      ~remove:(fun () _ sq -> Bytes.set board (Types.square_to_enum sq) no_piece)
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
      ~remove:(fun score piece sq -> Score.Infix.(score - Psqt.signed_value piece sq))
      ~add:(fun score piece sq -> Score.Infix.(score + Psqt.signed_value piece sq))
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

  (* Don't allow pinned pieces to attack as long as there are
     pinners on their original square. *)
  let[@inline] free_attackers pos colour attackers occupied =
    let ours = BB.bb_and attackers (pieces_of_colour pos colour) in
    let is_pin_active () =
      BB.overlaps occupied (pinners pos (Types.other_colour colour))
    in
    if BB.bb_not_zero ours && is_pin_active ()
    then BB.bb_and ours (BB.bb_not (blockers_for_king pos colour))
    else ours
  ;;

  (* Plays out the captures on [sq], cheapest piece first. [swap] is the material
     that [stm] has to win back. [wins] says whether the side that started the
     exchange comes out ahead if [stm] stops here. That side also wins ties. *)
  let rec wins_exchange pos sq stm attackers occupied swap wins =
    let attackers = BB.bb_and attackers occupied in
    let ours = free_attackers pos stm attackers occupied in
    let ours_of pt = BB.bb_and ours (pieces_of_pt pos pt) in
    let them = Types.other_colour stm in
    (* Moving a piece away can reveal a slider behind it. *)
    let[@inline] capture_with pt value ~reveals =
      let swap = value - swap in
      let is_decided = if wins then swap < 0 else swap <= 0 in
      if is_decided
      then not wins
      else (
        let occupied = BB.bb_xor occupied (BB.lsb (ours_of pt)) in
        let attackers = BB.bb_or attackers (reveals occupied) in
        wins_exchange pos sq them attackers occupied swap (not wins))
    in
    let nothing _ = BB.empty in
    let has pt = BB.bb_not_zero (ours_of pt) in
    let diagonals occupied =
      BB.bb_and (BB.attacks_bb_occupied Types.BISHOP sq occupied) (bishop_sliders pos)
    in
    let lines occupied =
      BB.bb_and (BB.attacks_bb_occupied Types.ROOK sq occupied) (rook_sliders pos)
    in
    if BB.bb_is_empty ours
    then wins
    else if has Types.PAWN
    then capture_with Types.PAWN Types.pawn_value ~reveals:diagonals
    else if has Types.KNIGHT
    then capture_with Types.KNIGHT Types.knight_value ~reveals:nothing
    else if has Types.BISHOP
    then capture_with Types.BISHOP Types.bishop_value ~reveals:diagonals
    else if has Types.ROOK
    then capture_with Types.ROOK Types.rook_value ~reveals:lines
    else if has Types.QUEEN
    then capture_with Types.QUEEN Types.queen_value ~reveals:(slider_attackers pos sq)
    else (
      let king_would_be_taken = BB.overlaps attackers (pieces_of_colour pos them) in
      if king_would_be_taken then wins else not wins)
  ;;

  (* Tests if the static exchange evaluation of a move is at least [threshold].
     Castling, promotions and en passant count as an even exchange. *)
  let see_ge ({ side_to_move; _ } as pos) m threshold =
    assert (Types.move_is_ok m);
    match Types.get_move_type m with
    | Types.PROMOTION | Types.EN_PASSANT | Types.CASTLING -> threshold <= 0
    | Types.NORMAL ->
      let src = Types.move_src m in
      let dst = Types.move_dst m in
      let gain =
        Option.value_map (piece_on pos dst) ~default:0 ~f:Types.piece_value - threshold
      in
      let risk = Types.piece_value (piece_on_exn pos src) - gain in
      if gain < 0
      then false
      else if risk <= 0
      then true
      else (
        let occupied = pieces pos |> BB.sq_xor_bb src |> BB.sq_xor_bb dst in
        wins_exchange
          pos
          dst
          (Types.other_colour side_to_move)
          (attackers_to_occupied pos dst occupied)
          occupied
          risk
          true)
  ;;

  let is_threefold_repetition { st = { repetition; _ }; _ } = repetition < 0

  (* Tests if any position since the last capture or pawn move was a repetition. *)
  let has_repeated { st; _ } =
    let rec helper plies st =
      plies >= 4
      && (st.repetition <> 0
          ||
          match st.previous with
          | Some previous -> helper (plies - 1) previous
          | None -> false)
    in
    helper (Int.min st.rule50 st.plies_from_null) st
  ;;

  let dark_squares = BB.box (UInt64.unbox (UInt64.of_int64 0xaa55aa55aa55aa55L))
  let light_squares = BB.bb_not dark_squares

  let has_dead_material pos =
    let knights = pieces_of_pt pos Types.KNIGHT in
    let bishops = pieces_of_pt pos Types.BISHOP in
    BB.bb_is_empty (BB.bb_or (pieces_of_pt pos Types.PAWN) (rook_sliders pos))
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
    { board = String.make 64 no_piece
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

  let piece_of_char = function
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
  ;;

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
        | '1' .. '8' as n -> scan pos rank (file + Char.to_int n - Char.to_int '0') (i + 1)
        | ch ->
          (match piece_of_char ch with
           | Some piece when file < 8 ->
             let sq = Types.square_of_enum ((rank * 8) + file) |> Option.value_exn in
             scan (put_piece pos piece sq) rank (file + 1) (i + 1)
           | _ -> Error "Invalid FEN placement"))
    in
    scan (mk ()) 7 0 0
  ;;

  let parse_clocks clocks =
    let number s =
      if String.for_all s ~f:Char.is_digit then Int.of_string_opt s else None
    in
    match List.map clocks ~f:number with
    | [] -> Ok (0, 1)
    | [ Some rule50 ] -> Ok (rule50, 1)
    | [ Some rule50; Some n ] when n <= Int.max_value / 2 -> Ok (rule50, n)
    | _ -> Error "Invalid FEN clocks"
  ;;

  let is_castling_field s =
    String.equal s "-"
    || String.for_all s ~f:(fun ch -> String.mem "KQkqABCDEFGHabcdefgh" ch)
  ;;

  (* Compatible with 3 standards: Normal FEN standard,
     Shredder-FEN that uses the letters of the columns on which the rooks began
     the game instead of KQkq and also X-FEN standard that, in case of Chess960,
     if an inner rook is associated with the castling right, the castling tag is
     replaced by the file letter of the involved rook, as for the Shredder-FEN. *)
  let add_castling pos ch =
    let colour = if Char.is_lowercase ch then Types.BLACK else Types.WHITE in
    let back_rank =
      List.map (Types.sqs_of_rank Types.RANK_1) ~f:(Types.relative_sq colour)
    in
    let is_rook sq =
      Option.exists
        (piece_on pos sq)
        ~f:(Types.equal_piece (Types.mk_piece colour Types.ROOK))
    in
    let rook_sq =
      match Char.uppercase ch with
      | 'K' -> List.find (List.rev back_rank) ~f:is_rook
      | 'Q' -> List.find back_rank ~f:is_rook
      | 'A' .. 'H' as file ->
        List.nth_exn back_rank (Char.to_int file - Char.to_int 'A')
        |> Option.some
        |> Option.filter ~f:is_rook
      | _ -> None
    in
    let king_sq = square_of_pt_and_colour pos Types.KING colour in
    match rook_sq with
    | Some rook_sq when List.mem back_rank king_sq ~equal:Types.equal_square ->
      set_castling_right pos colour rook_sq
    | _ -> pos
  ;;

  let is_ep_field s =
    String.equal s "-"
    || (String.length s = 2 && String.mem "abcdefgh" s.[0] && String.mem "36" s.[1])
  ;;

  let is_ep ({ side_to_move = us; _ } as pos) sq =
    let them = Types.other_colour us in
    Types.equal_rank Types.RANK_6 (Types.relative_rank_of_sq us sq)
    && BB.contains (pieces_of_colour_and_pt pos them Types.PAWN) (square_behind us sq)
    && is_empty pos sq
    && is_empty pos (square_behind them sq)
    && BB.overlaps
         (BB.pawn_attacks_bb_from_sq them sq)
         (pieces_of_colour_and_pt pos us Types.PAWN)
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
  let from_fen ?(chess960 = false) fen =
    let open Result.Let_syntax in
    match Utils.words fen with
    | board :: (("w" | "b") as colour) :: castling :: ep_square :: clocks
      when is_castling_field castling && is_ep_field ep_square ->
      let%bind rule50, fullmove = parse_clocks clocks in
      let%bind pos = parse_board board in
      let us = if String.equal colour "w" then Types.WHITE else Types.BLACK in
      let pos =
        String.fold
          castling
          ~init:{ pos with side_to_move = us; chess960 }
          ~f:add_castling
      in
      let ep_square =
        Types.parse_algrebraic_sq ep_square |> Result.ok |> Option.filter ~f:(is_ep pos)
      in
      let game_ply =
        Int.max (2 * (fullmove - 1)) 0 + Bool.to_int (Types.equal_colour us Types.BLACK)
      in
      let pos = set_state { pos with game_ply; st = { pos.st with rule50; ep_square } } in
      assert (pos_is_ok pos);
      if is_playable pos then Ok pos else Error "Illegal position"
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
