open Requin
module P = Position.Position
module T = Types.Types
module BB = Bitboard.Bitboard

let weights =
  Array.concat
    [ Array.sub Psqt.piece_square_table.(T.piece_type_to_enum T.PAWN) 8 48
    ; Array.sub Pawns.passed_bonus 1 6
    ; [| Pawns.isolated_score; Pawns.backward_score; Pawns.connected_score |]
    ]
;;

let features pos =
  let indices = ref [] in
  let add sign index = indices := (sign * index) :: !indices in
  let all = P.pieces_of_pt pos T.PAWN in
  let collect us sign =
    let them = T.other_colour us in
    let ours = P.pieces_of_colour_and_pt pos us T.PAWN in
    let theirs = P.pieces_of_colour_and_pt pos them T.PAWN in
    let enemy_attacks = BB.pawn_attacks_bb them theirs in
    let attacks = BB.pawn_attacks_bb us ours in
    let structure = Pawns.structure us ours ~theirs ~attacks ~enemy_attacks in
    let add_mask index mask = BB.fold_sq mask ~init:() ~f:(fun () _ -> add sign index) in
    add_mask 55 structure.isolated;
    add_mask 56 structure.backward;
    add_mask 57 structure.connected;
    let passed = Pawns.passed_pawns us ours ~all ~enemy_attacks in
    BB.fold_sq ours ~init:() ~f:(fun () sq ->
      add sign (T.square_to_enum (T.relative_sq us sq) - 7));
    BB.fold_sq passed ~init:() ~f:(fun () sq ->
      add sign (48 + T.rank_to_enum (T.relative_rank_of_sq us sq)))
  in
  collect T.WHITE 1;
  collect T.BLACK (-1);
  !indices
;;

let () =
  let stats = Search.mk_stats () in
  Array.iter (fun (s : Score.t) -> Printf.printf "%d %d " s.mg s.eg) weights;
  print_newline ();
  In_channel.fold_lines
    (fun () line ->
       match String.split_on_char '\t' line with
       | [ game; result; fen ] ->
         let pos = Result.get_ok (P.from_fen fen) in
         let white = T.equal_colour (P.side_to_move pos) T.WHITE in
         let phase = Material.game_phase pos in
         let score = Evaluation.evaluate_score ~pawn_table:stats.pawn_table pos in
         let value = Evaluation.interpolate score phase Material.scale_factor_normal in
         let quiet =
           (not (P.is_in_check pos))
           && Search.qsearch
                pos
                (-T.value_infinite)
                T.value_infinite
                white
                0
                ~stats
                ~qdepth:Search.qsearch_max_depth
                ~check_depth:Search.qsearch_check_depth
              = if white then value else -value
         in
         if quiet
         then (
           Printf.printf "%s %s %d %d %d %d" game result phase score.mg score.eg value;
           List.iter (Printf.printf " %d") (features pos);
           print_char '\n')
       | _ -> failwith "Expected game, result and FEN separated by tabs")
    ()
    stdin
;;
