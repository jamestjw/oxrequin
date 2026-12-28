open Base
open Requin
module P = Position.Position
module T = Types.Types
module TT = Transposition_table

let position fen = Stdlib.Result.get_ok (P.from_fen fen)

let%test_unit "UCI rejects a whole invalid position command and keeps the previous game" =
  let replies = ref [] in
  let send line = replies := line :: !replies in
  let command pos line = Uci.handle_line ~send pos line |> Option.value_exn in
  let finished = command Uci.initial_state "position fen 7k/6Q1/6K1/8/8/8/8/8 b - - 0 1" in
  let pos = command finished "position startpos moves e2e4 e7e4" in
  let pos = command pos "go depth 1" in
  [%test_result: string list]
    (List.rev !replies)
    ~expect:[ "info string Illegal move e7e4"; "bestmove 0000" ];
  let next = command pos "ucinewgame" in
  [%test_result: int64] (P.key next.pos) ~expect:(P.key P.from_start_pos);
  assert (Option.is_none (Uci.handle_line ~send next "quit"))
;;

let%test_unit "UCI accepts legal castling and rejects illegal moves and malformed boards" =
  let parse s = Uci.parse_position (Utils.words s) in
  let pos =
    parse "fen r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1 moves e1g1 e8c8"
    |> Stdlib.Result.get_ok
  in
  assert (T.equal_piece (P.piece_on_exn pos T.G1) T.W_KING);
  assert (T.equal_piece (P.piece_on_exn pos T.C8) T.B_KING);
  List.iter
    [ "startpos moves e2e5"
    ; "startpos moves e1g1"
    ; "fen 8/8/8/8/8/8/8/8 w - - 0 1"
    ; "fen 7k/8/8/8/8/8/8/8K w - - 0 1"
    ; "fen 4k3/8/8/8/8/8/8/4R1K1 w - - 0 1"
    ; "fen P3k3/8/8/8/8/8/8/4K3 w - - 0 1"
    ; "fen 4k3/8/8/8/8/8/8/p3K3 w - - 0 1"
    ]
    ~f:(fun command -> assert (Result.is_error (parse command)))
;;

let%test_unit "castling rights need a rook and a king on the back rank" =
  let has_rights fen = P.has_castling_rights (position fen) in
  assert (has_rights "4k3/8/8/8/8/8/8/R3K3 w A - 0 1");
  assert (not (has_rights "4k3/8/8/8/8/8/8/R3K3 w B - 0 1"));
  assert (not (has_rights "4k3/8/8/8/8/8/4K3/R7 w Q - 0 1"))
;;

let%test_unit "UCI searches normally with an unusable SyzygyPath" =
  let replies = ref [] in
  let send line = replies := line :: !replies in
  let command state line = Uci.handle_line ~send state line |> Option.value_exn in
  let state =
    command Uci.initial_state "setoption name SyzygyPath value /dev/null/no such tables:"
  in
  assert (
    List.equal String.equal !replies [ "info string Syzygy unavailable in this build" ]
    || List.equal String.equal !replies [ "info string No Syzygy tables found" ]);
  let state = command state "position fen k7/8/8/8/8/5n2/6b1/7K w - - 0 1" in
  let state = command state "go depth 1" in
  assert (List.exists !replies ~f:(String.equal "bestmove h1g2"));
  assert (not (List.exists !replies ~f:(String.is_substring ~substring:"tbhits")));
  ignore (command state "setoption name SyzygyPath value <empty>" : Uci.t);
  [%test_result: string] (List.hd_exn !replies) ~expect:"info string Syzygy disabled"
;;

let%test_unit "UCI reuses the hash table until a new game starts" =
  let nodes = ref 0 in
  let send line =
    match Utils.words line with
    | "info" :: "depth" :: words ->
      let rest = List.drop_while words ~f:(fun word -> not (String.equal word "nodes")) in
      nodes := Int.of_string (List.nth_exn rest 1)
    | _ -> ()
  in
  let search state =
    let state =
      List.fold
        [ "position startpos moves e2e4"; "go depth 4" ]
        ~init:state
        ~f:(fun state line -> Uci.handle_line ~send state line |> Option.value_exn)
    in
    state, !nodes
  in
  let state = Uci.handle_line ~send Uci.initial_state "ucinewgame" |> Option.value_exn in
  let state, first = search state in
  let state, repeated = search state in
  assert (repeated < first);
  let state = Uci.handle_line ~send state "ucinewgame" |> Option.value_exn in
  let _, fresh = search state in
  [%test_result: int] fresh ~expect:first
;;

let%test_unit "promotion hashes match a freshly loaded position" =
  let pos = position "7k/P7/8/8/8/8/8/4K3 w - - 0 1" in
  let promoted = position "Q6k/8/8/8/8/8/8/4K3 b - - 0 1" in
  let move = T.mk_move ~move_type:T.PROMOTION ~ppt:(Some T.QUEEN) T.A8 T.A7 in
  let child = P.do_move' pos move in
  List.iter [ P.key; P.pawn_key; P.material_key ] ~f:(fun key ->
    [%test_result: int64] (key child) ~expect:(key promoted));
  assert (Option.equal T.equal_piece (P.piece_on pos T.A7) (Some T.W_PAWN));
  assert (P.is_empty pos T.A8)
;;

let%test_unit "promotion capture updates material counts for both sides" =
  let parent = position "r3k2r/1P6/8/8/8/8/6P1/3QK3 w - - 0 1" in
  let move = T.mk_move ~move_type:T.PROMOTION ~ppt:(Some T.QUEEN) T.A8 T.B7 in
  let child = P.do_move' parent move in
  let expected = position "Q3k2r/8/8/8/8/8/6P1/3QK3 b - - 0 1" in
  [%test_result: int64] (P.material_key child) ~expect:(P.material_key expected);
  let evaluate pos = Evaluation.evaluate ~pawn_table:(Pawns.create ()) pos in
  [%test_result: int] (evaluate child) ~expect:(evaluate expected)
;;

let%test_unit "bishop and knight drive the lone king to a matching corner" =
  let stats = Search.mk_stats () in
  let score fen = Search.static_eval stats (position fen) true in
  let right = score "7k/8/5K2/8/3B4/4N3/8/8 w - - 1 1" in
  let wrong = score "k7/8/2K5/8/3B4/4N3/8/8 w - - 1 1" in
  assert (right > wrong && wrong > 0);
  [%test_result: int] (score "k7/8/2K5/8/4B3/3N4/8/8 w - - 1 1") ~expect:right;
  [%test_result: int] (score "8/8/4n3/3b4/8/5k2/8/7K b - - 1 1") ~expect:(-right);
  List.iter
    [ "7k/8/5K2/8/3B4/4N3/1P6/8 w - - 1 1"
    ; "7k/8/5K2/8/3B4/4n3/8/8 w - - 1 1"
    ; "7k/8/5K2/8/3B4/4B3/8/8 w - - 1 1"
    ]
    ~f:(fun fen ->
      let expected = Evaluation.evaluate ~pawn_table:stats.pawn_table (position fen) in
      [%test_result: int] (score fen) ~expect:expected)
;;

let check_bishop_knight_mate ~defender fen =
  let white = TT.mk ~megabytes:4 () in
  let black = TT.mk ~megabytes:4 () in
  let rec play pos ply =
    let fail reason =
      failwith (Printf.sprintf "%s after %d plies from %s" reason ply fen)
    in
    match Movegen.MoveGen.generate_legal pos with
    | [] ->
      if not (P.is_in_check pos) then fail "Stalemate";
      if not (T.equal_colour (P.side_to_move pos) defender) then fail "Wrong side mated"
    | legal ->
      if ply >= 100 then fail "Fifty-move draw";
      if P.has_dead_material pos then fail "Lost a minor piece";
      if P.is_threefold_repetition pos then fail "Threefold repetition";
      let tt = if P.is_white_to_move pos then white else black in
      let move = Search.get_best_move ~tt pos 7 in
      if not (List.mem legal move ~equal:T.equal_move) then fail "Illegal move";
      play (P.do_move' pos move) (ply + 1)
  in
  play (position fen) 0
;;

let%test_unit "White mates with bishop and knight within fifty moves after Nxg2" =
  check_bishop_knight_mate ~defender:T.BLACK "8/8/2KB4/7k/8/8/6N1/8 b - - 0 3"
;;

let%test_unit "Black mates with a light-squared bishop and knight within fifty moves" =
  check_bishop_knight_mate ~defender:T.WHITE "5K2/8/3n4/7k/2b5/8/8/8 b - - 0 1"
;;

let%test_unit "zero is a valid transposition key" =
  let table = TT.mk () in
  assert (Option.is_none (TT.probe table 0L));
  let store key =
    TT.store
      table
      ~key
      ~m:T.none_move
      ~depth:1
      ~bound:TT.BOUND_EXACT
      ~value:7
      ~eval_value:0
  in
  store 0L;
  store 0x100000000L;
  [%test_result: int] (Option.value_exn (TT.probe table 0L)).value ~expect:7;
  TT.clear table;
  assert (Option.is_none (TT.probe table 0L))
;;

let%test_unit "TT updates preserve the move across generation wraparound" =
  let table = TT.mk () in
  let key = 0x80000000ffffffffL in
  let move = T.mk_move T.E4 T.E2 in
  for i = 0 to 32 do
    TT.new_search table;
    TT.store
      table
      ~key
      ~m:(if i = 0 then move else T.none_move)
      ~depth:i
      ~bound:TT.BOUND_LOWER
      ~value:i
      ~eval_value:(-i);
    let entry = Option.value_exn (TT.probe table key) in
    assert (T.equal_move move entry.move);
    [%test_eq: int] entry.value i;
    [%test_eq: int] entry.eval_value (-i)
  done
;;

let%test_unit "finished games have no best move" =
  List.iter
    [ "7k/6Q1/6K1/8/8/8/8/8 b - - 0 1"; "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1" ]
    ~f:(fun fen -> assert (T.move_is_none (Search.get_best_move (position fen) 1)))
;;
