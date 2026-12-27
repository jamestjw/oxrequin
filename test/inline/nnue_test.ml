open Requin
module P = Position.Position
module T = Types.Types

let fixture width =
  let data = Bytes.make (32 + (2 * 771 * width)) '\000' in
  Bytes.blit_string "OXNNUE02" 0 data 0 8;
  List.iteri
    (fun i n -> Bytes.set_int32_le data (8 + (4 * i)) (Int32.of_int n))
    [ 768; width; 1024; 4096; 200 ];
  for i = 0 to (771 * width) - 1 do
    let row = i / width in
    let x = (((i * 11) + (row * 37)) mod 101) - 50 in
    let weight = if row = 768 then x + 500 else if row > 768 then x * 41 else x in
    Bytes.set_int16_le data (28 + (2 * i)) weight
  done;
  Bytes.set_int32_le data (Bytes.length data - 4) (-350000l);
  data
;;

let with_file data f =
  let path = Filename.temp_file "test network " ".nnue" in
  Fun.protect
    ~finally:(fun () -> Sys.remove path)
    (fun () ->
       Out_channel.with_open_bin path (fun channel -> output_bytes channel data);
       f path)
;;

let network width = with_file (fixture width) (fun path -> Result.get_ok (Nnue.load path))

let%test_unit "SCReLU matches Python integer predictions for both turns" =
  List.iter
    (fun (width, white, black) ->
       let net = network width in
       List.iter
         (fun (turn, expected) ->
            let fen = "4k3/8/8/8/8/8/8/R3K3 " ^ turn ^ " - - 0 1" in
            let s = Nnue.create net (Result.get_ok (P.from_fen fen)) in
            Nnue.For_testing.verify s 0;
            assert (Nnue.centipawns s 0 = expected);
            let value = ((expected * T.pawn_value) - 50) / 100 in
            assert (Nnue.evaluate s 0 = if turn = "w" then value else -value))
         [ "w", white; "b", black ])
    [ 128, -180, -151; 256, -520, -161; 512, -1041, -1519 ]
;;

let%test_unit "reject malformed or unsafe networks" =
  let bad data = with_file data (fun path -> assert (Result.is_error (Nnue.load path))) in
  bad (Bytes.of_string "OXNNUE02");
  let data = fixture 128 in
  bad (Bytes.sub data 0 (Bytes.length data - 1));
  List.iter
    (fun (offset, n) ->
       let copy = Bytes.copy data in
       Bytes.set_int32_le copy offset n;
       bad copy)
    [ 0, 0l; 8, 767l; 12, 0l; 16, 0l; 16, 1023l; 20, 4095l; 24, 0l ];
  Bytes.set_int16_le data 28 (-32768);
  bad data
;;

let%test_unit "accumulator bound includes the bias and 32 largest magnitudes" =
  let width = 128 in
  let neuron = width - 1 in
  let data = fixture width in
  let set row value =
    Bytes.set_int16_le data (28 + (2 * ((row * width) + neuron))) value
  in
  for row = 768 - 32 to 767 do
    set row (-1000)
  done;
  set 768 (-767);
  with_file data (fun path -> assert (Result.is_ok (Nnue.load path)));
  set 768 (-768);
  with_file data (fun path -> assert (Result.is_error (Nnue.load path)))
;;

let%test_unit "a capture switches output buckets without refreshing the hidden layer" =
  let width = 128 in
  let data = Bytes.make (28 + (2 * 785 * width) + 32) '\000' in
  Bytes.blit (fixture width) 0 data 0 28;
  Bytes.set data 7 '3';
  Bytes.set_int16_le data (28 + (2 * 768 * width)) 512;
  for bucket = 0 to 7 do
    let row = 769 + (2 * bucket) in
    Bytes.set_int16_le data (28 + (2 * row * width)) (bucket * 1024);
    Bytes.set_int32_le
      data
      (28 + (2 * 785 * width) + (4 * bucket))
      (Int32.of_int ((bucket - 4) * 262144))
  done;
  let net = with_file data (fun path -> Result.get_ok (Nnue.load path)) in
  let pos = P.from_fen "r3k3/5ppp/8/8/8/8/5PPP/R3K3 w - - 0 1" |> Result.get_ok in
  let stack = Nnue.create net pos in
  let check ply expected =
    Nnue.For_testing.verify stack ply;
    assert (Nnue.centipawns stack ply = expected)
  in
  check 0 (-25);
  Nnue.enter stack 1 (Uci.play_moves pos [ "a1a8" ] |> Result.get_ok);
  check 1 (-50);
  Nnue.enter stack 1 (Uci.play_moves pos [ "a1a2" ] |> Result.get_ok);
  check 1 (-25);
  assert (Nnue.centipawns (Nnue.create net P.from_start_pos) 0 = 125)
;;

let%test_unit "interpolated outputs switch on a capture inside the old range" =
  let width = 512 in
  let biases = 28 + (2 * 823 * width) in
  let data = Bytes.make (biases + (4 * 27)) '\000' in
  Bytes.blit (fixture width) 0 data 0 28;
  Bytes.set data 7 '4';
  for i = 0 to 26 do
    Bytes.set_int32_le data (biases + (4 * i)) (Int32.of_int ((i - 4) * 524288))
  done;
  let net = with_file data (fun path -> Result.get_ok (Nnue.load path)) in
  let pos = P.from_fen "r3k3/5ppp/8/8/8/8/4PPPP/R3K3 w - - 0 1" |> Result.get_ok in
  let stack = Nnue.create net pos in
  assert (Nnue.centipawns stack 0 = 25);
  Nnue.enter stack 1 (Uci.play_moves pos [ "a1a8" ] |> Result.get_ok);
  assert (Nnue.centipawns stack 1 = 0);
  assert (Nnue.centipawns (Nnue.create net P.from_start_pos) 0 = 550);
  let kings = P.from_fen "4k3/8/8/8/8/8/8/4K3 w - - 0 1" |> Result.get_ok in
  assert (Nnue.centipawns (Nnue.create net kings) 0 = -100)
;;

let%test_unit "lazy sums match full refresh across skipped plies and siblings" =
  let net = network 128 in
  let rng = Random.State.make [| 126 |] in
  let walk root depth =
    let stack = Nnue.create net root in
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
  let load path = command state ("setoption name EvalFile value " ^ path) in
  let state = with_file (fixture 128) load in
  assert (not (cached state));
  assert (P.static_eval state.pos ~compute:(fun _ -> T.value_none) = T.value_none);
  let net = Option.get state.network in
  assert (List.hd !replies = "info string EvalFile " ^ Nnue.fingerprint net);
  let state = command state "setoption name Hash value 1" in
  let resized = state.tt in
  let state = command state "ucinewgame" in
  assert (Option.get state.network == net);
  let state = command state "go depth 3" in
  assert (cached state);
  let state =
    with_file Bytes.empty (fun path ->
      command state ("setoption name EvalFile value " ^ path))
  in
  assert (Option.get state.network == net && cached state);
  assert (String.starts_with ~prefix:"info string EvalFile error:" (List.hd !replies));
  let state = command state "setoption name EvalFile value <empty>" in
  assert (state.tt == resized && state.hash_megabytes = 1);
  assert (Option.is_none state.network && not (cached state))
;;
