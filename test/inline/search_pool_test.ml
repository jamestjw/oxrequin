open Base
open Requin
module Pool = Search_pool
module Domain = Stdlib.Domain
module Atomic = Stdlib.Atomic

let with_pool size f =
  let pool = Pool.create size in
  Stdlib.Fun.protect ~finally:(fun () -> Pool.close pool) (fun () -> f pool)
;;

let%test_unit "single runs only main and remains usable after close" =
  let helper _ = failwith "unexpected helper" in
  List.iter
    [ Pool.single; Pool.create 1 ]
    ~f:(fun pool ->
      Pool.close pool;
      [%test_eq: int] (Pool.size pool) 1;
      [%test_eq: int] (Pool.run pool ~helper ~main:(fun () -> 42)) 42)
;;

let%test_unit "each helper runs once per search on its own persistent domain" =
  with_pool 3 (fun pool ->
    [%test_eq: int] (Pool.size pool) 3;
    let caller = (Domain.self () :> int) in
    let domains = Array.create ~len:3 caller in
    let calls = Array.create ~len:3 0 in
    let helper index =
      let id = (Domain.self () :> int) in
      if calls.(index) = 0
      then domains.(index) <- id
      else if domains.(index) <> id
      then failwith "helper changed domains";
      calls.(index) <- calls.(index) + 1
    in
    for round = 1 to 100 do
      let id = Pool.run pool ~helper ~main:(fun () -> (Domain.self () :> int)) in
      [%test_eq: int] id caller;
      [%test_eq: int array] calls [| 0; round; round |]
    done;
    [%test_eq: bool]
      (List.contains_dup (Array.to_list domains) ~compare:Int.compare)
      false)
;;

let wait_for flag =
  let deadline = Unix.gettimeofday () +. 5. in
  while not (Atomic.get flag) do
    if Float.(Unix.gettimeofday () > deadline) then failwith "pool rendezvous timed out";
    Domain.cpu_relax ()
  done
;;

let%test_unit "main runs concurrently and its exception waits for helper cleanup" =
  with_pool 2 (fun pool ->
    let started = Atomic.make false in
    let cancel = Atomic.make false in
    let finished = Atomic.make false in
    let helper _ =
      Atomic.set started true;
      wait_for cancel;
      Atomic.set finished true
    in
    let main () =
      Stdlib.Fun.protect
        ~finally:(fun () -> Atomic.set cancel true)
        (fun () ->
           wait_for started;
           raise Stdlib.Exit)
    in
    match Pool.run pool ~helper ~main with
    | () -> assert false
    | exception Stdlib.Exit -> [%test_eq: bool] (Atomic.get finished) true)
;;

let%test_unit "a failed helper leaves the pool ready for the next search" =
  with_pool 3 (fun pool ->
    let calls = Atomic.make 0 in
    let helper index = if index = 1 then raise Stdlib.Exit else Atomic.incr calls in
    (match Pool.run pool ~helper ~main:ignore with
     | () -> assert false
     | exception Stdlib.Exit -> [%test_eq: int] (Atomic.get calls) 1);
    Pool.run pool ~helper:(fun _ -> Atomic.incr calls) ~main:ignore;
    [%test_eq: int] (Atomic.get calls) 3)
;;

let%test_unit "closing an idle pool is idempotent and prevents further searches" =
  let pool = Pool.create 2 in
  Pool.close pool;
  Pool.close pool;
  match Pool.run pool ~helper:ignore ~main:ignore with
  | () -> assert false
  | exception Invalid_argument _ -> ()
;;

let%test_unit "concurrent updates to distinct occupied slots keep their scores" =
  let module TT = Transposition_table in
  with_pool 3 (fun pool ->
    let tt = TT.mk () in
    let key id = Stdlib.Int64.shift_left (Int64.of_int id) 32 in
    let put id depth =
      TT.store
        tt
        ~key:(key id)
        ~m:Types.Types.none_move
        ~depth
        ~bound:TT.BOUND_EXACT
        ~value:id
        ~eval_value:0
    in
    for id = 0 to Pool.size pool - 1 do
      put id 1
    done;
    let write id =
      for depth = 1 to 100 do
        put id depth;
        let entry = Option.value_exn (TT.probe tt (key id)) in
        [%test_eq: int] entry.value id;
        [%test_eq: int] entry.depth depth
      done
    in
    Pool.run pool ~helper:write ~main:(fun () -> write 0);
    TT.clear tt;
    assert (Option.is_none (TT.probe tt 0L)))
;;

let%test_unit "a packed entry never returns a different key's score during replacement" =
  let module TT = Transposition_table in
  with_pool 3 (fun pool ->
    let tt = TT.mk () in
    let exercise id =
      for round = 0 to 999 do
        let value = (id * 4) + Int.rem round 4 in
        let key = Stdlib.Int64.shift_left (Int64.of_int value) 32 in
        TT.store
          tt
          ~key
          ~m:Types.Types.none_move
          ~depth:3
          ~bound:TT.BOUND_LOWER
          ~value
          ~eval_value:(-value);
        Option.iter (TT.probe tt key) ~f:(fun entry ->
          [%test_eq: int] entry.value value;
          [%test_eq: int] entry.eval_value (-value))
      done
    in
    Pool.run pool ~helper:exercise ~main:(fun () -> exercise 0))
;;

let%test_unit "an immediate stop still reports depth one and returns its move" =
  with_pool 2 (fun pool ->
    let cancel = Atomic.make true in
    let reports = ref [] in
    let on_info (info : Search.info) = reports := info :: !reports in
    let best =
      Search.get_best_move ~pool ~cancel ~on_info Position.Position.from_start_pos 6
    in
    match !reports with
    | [ { depth = 1; pv = move :: _; _ } ] -> assert (Types.Types.equal_move best move)
    | _ -> failwith "expected a single depth-one report")
;;

let%test_unit "cancel returns the last completed move and a new search starts cleanly" =
  let module P = Position.Position in
  let module T = Types.Types in
  with_pool 3 (fun pool ->
    let cancel = Atomic.make false in
    let reports = ref [] in
    let on_info (info : Search.info) =
      reports := info :: !reports;
      if info.depth = 3 then Atomic.set cancel true
    in
    let best = Search.get_best_move ~pool ~cancel ~on_info P.from_start_pos 6 in
    [%test_eq: int list] (List.map !reports ~f:(fun i -> i.depth)) [ 3; 2; 1 ];
    let last = List.hd_exn !reports in
    assert (T.equal_move best (List.hd_exn last.pv));
    [%test_eq: int] last.nodes (last.main_nodes + last.qnodes);
    [%test_eq: int] last.nps (Int.of_float (Float.of_int last.nodes /. last.elapsed));
    let mate = P.from_fen "7k/5K2/5N2/4N3/8/8/8/8 w - - 0 1" |> Stdlib.Result.get_ok in
    let best = Search.get_best_move ~pool mate 3 in
    let after = P.do_move' mate best in
    assert (P.is_in_check after);
    assert (T.move_is_none (Search.get_best_move ~pool after 2)))
;;
