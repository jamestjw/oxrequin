open Base
open Requin
module BB = Bitboard.Bitboard
module P = Position.Position
module T = Types.Types

let%test_unit "only pawns ahead can stop a passer on its own or an adjacent file" =
  let squares =
    List.filter T.all_squares ~f:(fun sq ->
      let rank = T.rank_to_enum (T.rank_of_sq sq) in
      rank > 0 && rank < 7)
  in
  List.iter [ T.WHITE; T.BLACK ] ~f:(fun us ->
    let rank sq = T.rank_to_enum (T.relative_rank_of_sq us sq) in
    List.iter squares ~f:(fun pawn ->
      List.iter squares ~f:(fun other ->
        if not (T.equal_square pawn other)
        then (
          let ours = BB.square_bb pawn in
          let theirs = BB.square_bb other in
          let all = BB.bb_or ours theirs in
          let enemy_attacks = BB.pawn_attacks_bb (T.other_colour us) theirs in
          let passed = Pawns.passed_pawns us ours ~all ~enemy_attacks in
          let ahead = rank other > rank pawn in
          let files = T.distance_by_file pawn other in
          [%test_result: bool] (BB.bb_is_empty passed) ~expect:(ahead && files <= 1);
          let friendly = Pawns.passed_pawns us all ~all ~enemy_attacks:BB.empty in
          [%test_result: bool]
            (BB.bb_is_empty (BB.bb_and friendly ours))
            ~expect:(ahead && files = 0)))))
;;

let position fen = P.from_fen fen |> Stdlib.Result.get_ok

let structure us friendly enemies =
  let mask = List.fold ~init:BB.empty ~f:BB.bb_or_sq in
  let ours = mask friendly in
  let theirs = mask enemies in
  let attacks = BB.pawn_attacks_bb us ours in
  let enemy_attacks = BB.pawn_attacks_bb (T.other_colour us) theirs in
  Pawns.structure us ours ~theirs ~attacks ~enemy_attacks
;;

let%test_unit "isolation depends on adjacent files, not ranks or doubled pawns" =
  let pawns = structure T.WHITE [ T.A2; T.A4; T.G6; T.H2 ] [ T.B4 ] in
  assert (BB.equal pawns.isolated (BB.bb_or_sq (BB.square_bb T.A2) T.A4));
  assert (BB.bb_is_empty pawns.backward)
;;

let%test_unit "connected pawns are defended by a pawn or side by side" =
  let white = structure T.WHITE [ T.B2; T.C3; T.D3 ] [] in
  let black = structure T.BLACK [ T.B7; T.C6; T.D6 ] [] in
  assert (BB.equal white.connected (BB.bb_or_sq (BB.square_bb T.C3) T.D3));
  assert (BB.equal black.connected (BB.bb_or_sq (BB.square_bb T.C6) T.D6));
  let chain = structure T.WHITE [ T.A2; T.B3; T.C4 ] [] in
  assert (BB.equal chain.connected (BB.bb_or_sq (BB.square_bb T.B3) T.C4))
;;

let%test_unit "a backward pawn trails its neighbours and cannot safely advance" =
  let white = structure T.WHITE [ T.C4; T.D3 ] [ T.E5 ] in
  let black = structure T.BLACK [ T.C5; T.D6 ] [ T.D5 ] in
  assert (BB.equal white.backward (BB.square_bb T.D3));
  assert (BB.equal black.backward (BB.square_bb T.D6));
  let safe = structure T.WHITE [ T.C4; T.D3 ] [] in
  let supported = structure T.WHITE [ T.C4; T.D3; T.E2 ] [ T.E5 ] in
  assert (BB.bb_is_empty safe.backward);
  assert (BB.bb_is_empty supported.backward)
;;

let%test_unit "a passed pawn on the sixth rank gets the same bonus for either side" =
  let table = Pawns.create () in
  let score fen = Pawns.score (Pawns.probe table (position fen)) in
  let white = score "4k3/8/P7/8/8/8/8/4K3 w - - 0 1" in
  let black = score "4k3/8/8/8/8/7p/8/4K3 b - - 0 1" in
  [%test_result: int] white.mg ~expect:(T.pawn_value + 120 - 13);
  [%test_result: int] white.eg ~expect:(T.pawn_value + 40 - 28);
  [%test_result: int] black.mg ~expect:(-white.mg);
  [%test_result: int] black.eg ~expect:(-white.eg)
;;

let%test_unit "advancing a passer from sixth to seventh improves its combined score" =
  List.iter [ T.WHITE; T.BLACK ] ~f:(fun us ->
    let score sq =
      let sq = T.relative_sq us sq in
      let psq = P.signed_psq_value (T.mk_piece us T.PAWN) sq in
      let psq = if T.equal_colour us T.WHITE then psq else Score.neg psq in
      Score.add psq (Pawns.passed_score us (BB.square_bb sq))
    in
    List.iter (T.sqs_of_rank T.RANK_6) ~f:(fun sixth ->
      let seventh = Option.value_exn (T.sq_plus_dir sixth T.NORTH) in
      for phase = Material.phase_endgame to Material.phase_midgame do
        let value sq =
          Evaluation.interpolate (score sq) phase Material.scale_factor_normal
        in
        assert (value seventh > value sixth)
      done))
;;

let%test_unit "reusing a pawn table preserves non-pawn evaluation and handles collisions" =
  let pawn_table = Pawns.create () in
  let a = position "4k3/8/8/3p4/4P3/8/8/4K3 w - - 0 1" in
  let b = position "4k3/8/8/3p4/4P3/2N5/8/4K3 b - - 0 1" in
  let c = position "4k3/8/8/P7/8/8/8/4K3 w - - 0 1" in
  let pawn_key = Int64.bit_xor (P.pawn_key a) Int64.min_value in
  let c = { c with st = { c.st with pawn_key } } in
  List.iter [ a; b; c; a ] ~f:(fun pos ->
    [%test_result: int]
      (Evaluation.evaluate ~pawn_table pos)
      ~expect:(Evaluation.evaluate ~pawn_table:(Pawns.create ()) pos))
;;
