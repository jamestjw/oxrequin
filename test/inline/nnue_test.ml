open Requin
module P = Position.Position
module T = Types.Types
module B = Bitboard.Bitboard

let fixture
      ?(buckets = 1)
      ?(scale = 1024)
      ?(input = fun _ _ -> 0)
      ?(hidden_bias = fun _ -> 0)
      ?(output_weight = fun _ _ -> 0)
      ?(output_bias = fun _ -> 0)
      width
  =
  let magic =
    match buckets with
    | 1 -> "OXNNUE02"
    | 8 -> "OXNNUE03"
    | 27 -> "OXNNUE04"
    | _ -> invalid_arg "unsupported fixture"
  in
  let data = Buffer.create 1024 in
  let add_int n = Buffer.add_int32_le data (Int32.of_int n) in
  let add_weights count weight =
    Seq.init count weight |> Seq.iter (Buffer.add_int16_le data)
  in
  Buffer.add_string data magic;
  List.iter add_int [ 768; width; scale; 4096; 200 ];
  Seq.init 768 input |> Seq.iter (add_weights width);
  add_weights width hidden_bias;
  Seq.init buckets output_weight |> Seq.iter (add_weights (2 * width));
  Seq.init buckets output_bias |> Seq.iter add_int;
  Buffer.contents data
;;

let sample width =
  let value row neuron =
    let i = (row * width) + neuron in
    (((i * 11) + (row * 37)) mod 101) - 50
  in
  fixture
    ~input:value
    ~hidden_bias:(fun i -> value 768 i + 500)
    ~output_weight:(fun _ i -> value (769 + (i / width)) (i mod width) * 41)
    ~output_bias:(fun _ -> -350000)
    width
;;

let with_file bytes f =
  let eval_file = Filename.temp_file "test network " ".nnue" in
  Fun.protect
    ~finally:(fun () -> Sys.remove eval_file)
    (fun () ->
       Out_channel.with_open_bin eval_file (fun channel -> output_string channel bytes);
       f eval_file)
;;

let decode_network bytes = Result.get_ok (Nnue.For_testing.decode bytes)

let%test_unit "SCReLU matches Python integer predictions for both turns" =
  List.iter
    (fun (width, white_cp, black_cp) ->
       let network = decode_network (sample width) in
       List.iter
         (fun (turn, expected) ->
            let fen = "4k3/8/8/8/8/8/8/R3K3 " ^ turn ^ " - - 0 1" in
            let stack = Nnue.create network (Result.get_ok (P.from_fen fen)) in
            Nnue.For_testing.verify stack 0;
            assert (Nnue.centipawns stack 0 = expected);
            let value = ((expected * T.pawn_value) - 50) / 100 in
            assert (Nnue.evaluate stack 0 = if turn = "w" then value else -value))
         [ "w", white_cp; "b", black_cp ])
    [ 128, -180, -151; 256, -520, -161; 512, -1041, -1519 ]
;;

let%test_unit "reject malformed or unsafe networks" =
  let bad bytes = assert (Result.is_error (Nnue.For_testing.decode bytes)) in
  bad "OXNNUE02";
  let bytes = fixture 128 in
  bad (String.sub bytes 0 (String.length bytes - 1));
  List.iter
    (fun (offset, n) ->
       let copy = Bytes.of_string bytes in
       Bytes.set_int32_le copy offset n;
       bad (Bytes.to_string copy))
    [ 0, 0l; 8, 767l; 12, 0l; 20, 4095l; 24, 0l ];
  bad (fixture ~input:(fun row i -> if row = 0 && i = 0 then -32768 else 0) 128)
;;

let%test_unit "accumulator scale must be a power of two from 1 through 8192" =
  let accepted scale = Result.is_ok (Nnue.For_testing.decode (fixture ~scale 128)) in
  assert (List.for_all accepted [ 1; 8192 ]);
  assert (List.for_all (Fun.negate accepted) [ -1; 0; 1023; 16384 ])
;;

let%test_unit "accumulator bound includes the bias and 32 largest magnitudes" =
  let width = 128 in
  let input row neuron =
    if neuron <> width - 1 then 0 else if row >= 768 - 32 then -1000 else 1
  in
  let decode bias =
    fixture ~input ~hidden_bias:(fun _ -> bias) width |> Nnue.For_testing.decode
  in
  assert (Result.is_ok (decode (-767)));
  assert (decode (-768) = Error "unsafe NNUE accumulator range")
;;

let%test_unit "a capture switches output buckets without refreshing the hidden layer" =
  let network =
    fixture
      ~buckets:8
      ~hidden_bias:(fun i -> if i = 0 then 512 else 0)
      ~output_weight:(fun bucket i -> if i = 0 then bucket * 1024 else 0)
      ~output_bias:(fun bucket -> (bucket - 4) * 262144)
      128
    |> decode_network
  in
  let pos = P.from_fen "r3k3/5ppp/8/8/8/8/5PPP/R3K3 w - - 0 1" |> Result.get_ok in
  let stack = Nnue.create network pos in
  let check ply expected =
    Nnue.For_testing.verify stack ply;
    assert (Nnue.centipawns stack ply = expected)
  in
  check 0 (-25);
  Nnue.enter stack 1 (Uci.play_moves pos [ "a1a8" ] |> Result.get_ok);
  check 1 (-50);
  Nnue.enter stack 1 (Uci.play_moves pos [ "a1a2" ] |> Result.get_ok);
  check 1 (-25);
  assert (Nnue.centipawns (Nnue.create network P.from_start_pos) 0 = 125)
;;

let%test_unit "interpolated outputs switch on a capture inside the old range" =
  let network =
    fixture ~buckets:27 ~output_bias:(fun i -> (i - 4) * 524288) 512 |> decode_network
  in
  let pos = P.from_fen "r3k3/5ppp/8/8/8/8/4PPPP/R3K3 w - - 0 1" |> Result.get_ok in
  let stack = Nnue.create network pos in
  assert (Nnue.centipawns stack 0 = 25);
  Nnue.enter stack 1 (Uci.play_moves pos [ "a1a8" ] |> Result.get_ok);
  assert (Nnue.centipawns stack 1 = 0);
  assert (Nnue.centipawns (Nnue.create network P.from_start_pos) 0 = 550);
  let kings = P.from_fen "4k3/8/8/8/8/8/8/4K3 w - - 0 1" |> Result.get_ok in
  assert (Nnue.centipawns (Nnue.create network kings) 0 = -100)
;;

let%test_unit "bishop and knight override NNUE only on the last pawn capture" =
  let pos = P.from_fen "8/8/2KB4/7k/8/4N3/6p1/8 w - - 0 3" |> Result.get_ok in
  let network = decode_network (sample 128) in
  let stack = Nnue.create network pos in
  let stats = Search.mk_stats ~nnue_stack:stack () in
  let enter move =
    let child = Uci.play_moves pos [ move ] |> Result.get_ok in
    Nnue.enter stack 1 child;
    Search.static_eval ~ply:1 stats child false
  in
  let capture = P.from_fen "8/8/2KB4/7k/8/8/6N1/8 b - - 0 3" |> Result.get_ok in
  let expected = Search.static_eval (Search.mk_stats ()) capture false in
  assert (expected < 0);
  assert (enter "e3g2" = expected);
  let quiet = enter "e3f5" in
  Nnue.For_testing.verify stack 1;
  assert (quiet = -Nnue.evaluate stack 1)
;;

let%test_unit "changed squares include special moves and Chess960 swaps" =
  let check ?(chess960 = false) fen move squares =
    let parent = Result.get_ok (P.from_fen ~chess960 fen) in
    let child = Result.get_ok (Uci.play_moves parent [ move ]) in
    let expected = List.fold_left B.bb_or_sq B.empty squares in
    assert (B.equal expected (Nnue.For_testing.changed_squares parent child))
  in
  check "1r2k3/P7/8/8/8/8/8/4K3 w - - 0 1" "a7b8q" [ T.A7; T.B8 ];
  check "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1" "e5d6" [ T.E5; T.D5; T.D6 ];
  check ~chess960:true "4k3/8/8/8/8/8/8/5KR1 w G - 0 1" "f1g1" [ T.F1; T.G1 ]
;;

let%test_unit "lazy sums match full refresh across skipped plies and siblings" =
  let network = decode_network (sample 128) in
  let rng = Random.State.make [| 126 |] in
  let walk root depth =
    let stack = Nnue.create network root in
    let rec descend pos ply =
      if ply mod 3 = 0 || ply = depth then Nnue.For_testing.verify stack ply;
      if ply < depth
      then (
        let child pos =
          Nnue.enter stack (ply + 1) pos;
          descend pos (ply + 1)
        in
        if not (P.is_in_check pos)
        then (
          Nnue.enter stack (ply + 1) (P.do_null_move pos);
          Nnue.For_testing.verify stack (ply + 1));
        match Movegen.MoveGen.generate_legal pos with
        | [] -> ()
        | moves ->
          let move () = List.nth moves (Random.State.int rng (List.length moves)) in
          child (P.do_move' pos (move ()));
          let siblings = if ply = 0 then moves else [ move () ] in
          List.iter
            (fun m ->
               Nnue.enter stack (ply + 1) (P.do_move' pos m);
               Nnue.For_testing.verify stack (ply + 1))
            siblings)
    in
    descend root 0
  in
  walk P.from_start_pos T.max_ply;
  List.iter
    (fun (chess960, fen) -> walk (Result.get_ok (P.from_fen ~chess960 fen)) 3)
    [ false, "4k3/8/8/8/8/8/8/R3K2R w KQ - 0 1"
    ; false, "1r2k3/P7/8/8/8/8/8/4K3 w - - 0 1"
    ; false, "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1"
    ; true, "4k3/8/8/8/8/8/8/5KR1 w G - 0 1"
    ]
;;

let%test_unit "EvalFile changes invalidate caches and failed loads preserve them" =
  let replies = ref [] in
  let command state line =
    Uci.handle_line ~send:(fun s -> replies := s :: !replies) state line |> Option.get
  in
  let cached (state : Uci.t) =
    List.exists
      (fun m ->
         Option.is_some
           (Transposition_table.probe state.tt (P.key (P.do_move' state.pos m))))
      (Movegen.MoveGen.generate_legal state.pos)
  in
  let state = command Uci.initial_state "ucinewgame" in
  let state = command state "go depth 3" in
  assert (cached state);
  P.set_static_eval state.pos 42;
  let load eval_file = command state ("setoption name EvalFile value " ^ eval_file) in
  let state = with_file (sample 128) load in
  assert (not (cached state));
  assert (P.static_eval state.pos ~compute:(fun _ -> T.value_none) = T.value_none);
  let network = Option.get state.network in
  assert (List.hd !replies = "info string EvalFile " ^ Nnue.fingerprint network);
  let state = command state "setoption name Hash value 1" in
  let resized = state.tt in
  let state = command state "ucinewgame" in
  assert (Option.get state.network == network);
  let state = command state "go depth 3" in
  assert (cached state);
  let state =
    with_file "" (fun eval_file ->
      command state ("setoption name EvalFile value " ^ eval_file))
  in
  assert (Option.get state.network == network && cached state);
  assert (String.starts_with ~prefix:"info string EvalFile error:" (List.hd !replies));
  let state = command state "setoption name EvalFile value <empty>" in
  assert (state.tt == resized && state.hash_megabytes = 1);
  assert (Option.is_none state.network && not (cached state))
;;
