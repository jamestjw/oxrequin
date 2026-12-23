open Base
open Requin
module P = Position.Position
module T = Types.Types
module E = Evaluation

let position fen = P.from_fen fen |> Stdlib.Result.get_ok

let flip fen =
  match String.split fen ~on:' ' with
  | [ board; side; "-"; "-"; rule50; ply ] ->
    let swap_case c =
      if Char.is_uppercase c then Char.lowercase c else Char.uppercase c
    in
    let board =
      String.split board ~on:'/'
      |> List.rev_map ~f:(String.map ~f:swap_case)
      |> String.concat ~sep:"/"
    in
    let side = if String.equal side "w" then "b" else "w" in
    String.concat ~sep:" " [ board; side; "-"; "-"; rule50; ply ]
  | _ -> invalid_arg "expected a FEN without castling or en passant"
;;

let pieces fen =
  let pos = position fen in
  let pawns = Pawns.evaluate pos in
  E.evaluate_pieces pos T.WHITE (Pawns.attacks pawns T.BLACK)
;;

let passers fen =
  let pos = position fen in
  E.passer_score pos T.WHITE (Pawns.passed (Pawns.evaluate pos))
;;

let%test_unit "swapping colours negates every evaluation term" =
  List.iter
    [ "r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P1B2/2PBPN2/PP1N1PPP/R2QK2R w - - 0 8"
    ; "2r3k1/5ppp/p2qp3/1p1b4/3P4/P2Q1N2/1P3PPP/4R1K1 b - - 0 25"
    ; "3r2k1/1P3ppp/2n5/8/3p4/1B2q3/P3RPPP/1Q4K1 w - - 0 1"
    ; "8/2P2k2/3n4/1K6/6p1/5p2/8/2B5 b - - 0 1"
    ]
    ~f:(fun fen ->
      let terms fen =
        let pos = position fen in
        let pawns = Pawns.evaluate pos in
        let side us =
          Score.add
            (E.evaluate_pieces pos us (Pawns.attacks pawns (T.other_colour us)))
            (E.passer_score pos us (Pawns.passed pawns))
        in
        side T.WHITE, side T.BLACK
      in
      let white, black = terms fen in
      let flipped_white, flipped_black = terms (flip fen) in
      assert (Poly.equal (white, black) (flipped_black, flipped_white)))
;;

let%test_unit "each piece type has its own king ring weight" =
  [%test_result: int]
    (Array.length E.king_ring_attack)
    ~expect:(T.piece_type_to_enum T.QUEEN + 1);
  let ring pt = E.king_ring_attack.(T.piece_type_to_enum pt) in
  assert (Poly.equal (ring T.PAWN) Score.zero);
  assert (Poly.equal (ring T.QUEEN) (Score.mk 30 27))
;;

let%test_unit "rooks prefer open files to half-open and closed ones" =
  let open_file = pieces "6k1/1p6/8/8/8/8/1P6/R5K1 w - - 0 1" in
  let half_open = pieces "6k1/p7/8/8/8/8/1P6/R5K1 w - - 0 1" in
  let closed = pieces "6k1/1p6/8/8/8/8/P7/R5K1 w - - 0 1" in
  assert (open_file.eg > half_open.eg && half_open.eg > closed.eg)
;;

let%test_unit "passers gain from a near king, a far enemy king and a free path" =
  let near = passers "k7/8/8/4P3/4K3/8/8/8 w - - 0 1" in
  let far = passers "k7/8/8/4P3/8/8/8/4K3 w - - 0 1" in
  let guarded = passers "8/4k3/8/4P3/4K3/8/8/8 w - - 0 1" in
  let blocked = passers "k7/8/4n3/4P3/4K3/8/8/8 w - - 0 1" in
  assert (near.eg > far.eg && near.eg > guarded.eg);
  assert (near.mg > blocked.mg && near.eg > blocked.eg)
;;
