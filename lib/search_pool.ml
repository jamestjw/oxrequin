type job =
  { generation : int
  ; helper : int -> unit
  ; mutable remaining : int
  ; mutable failure : (exn * Printexc.raw_backtrace) option
  }

type command =
  | Idle of int
  | Run of job
  | Stop

type pool =
  { size : int
  ; mutex : Mutex.t
  ; ready : Condition.t
  ; finished : Condition.t
  ; mutable command : command
  ; mutable domains : unit Domain.t list
  }

type t =
  | Single
  | Pool of pool

let single = Single

let size = function
  | Single -> 1
  | Pool pool -> pool.size
;;

let capture f x =
  try Ok (f x) with
  | exn -> Error (exn, Printexc.get_raw_backtrace ())
;;

let rec await pool previous =
  match pool.command with
  | Stop -> None
  | Run job when job.generation <> previous -> Some job
  | Idle _ | Run _ ->
    Condition.wait pool.ready pool.mutex;
    await pool previous
;;

let rec worker pool index previous =
  match Mutex.protect pool.mutex (fun () -> await pool previous) with
  | None -> ()
  | Some job ->
    let result = capture job.helper index in
    Mutex.protect pool.mutex (fun () ->
      (match result with
       | Error failure when Option.is_none job.failure -> job.failure <- Some failure
       | _ -> ());
      job.remaining <- job.remaining - 1;
      if job.remaining = 0 then Condition.signal pool.finished);
    worker pool index job.generation
;;

let close = function
  | Single -> ()
  | Pool pool ->
    Mutex.protect pool.mutex (fun () ->
      match pool.command with
      | Run _ -> invalid_arg "Search_pool.close: search in progress"
      | Stop -> ()
      | Idle _ ->
        pool.command <- Stop;
        Condition.broadcast pool.ready);
    List.iter Domain.join pool.domains;
    pool.domains <- []
;;

let create size =
  if size < 1 then invalid_arg "Search_pool.create: size must be positive";
  if size = 1
  then single
  else (
    let pool =
      { size
      ; mutex = Mutex.create ()
      ; ready = Condition.create ()
      ; finished = Condition.create ()
      ; command = Idle 0
      ; domains = []
      }
    in
    try
      for index = 1 to size - 1 do
        (* OxCaml's Multicore keeps domains alive after downsizing. We join
           them on resize and guard the nonportable job queue with pool.mutex. *)
        let domain =
          (Domain.spawn [@alert "-do_not_spawn_domains-unsafe_multidomain"]) (fun () ->
            worker pool index 0)
        in
        pool.domains <- domain :: pool.domains
      done;
      Pool pool
    with
    | exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      close (Pool pool);
      Printexc.raise_with_backtrace exn backtrace)
;;

let run t ~helper ~main =
  match t with
  | Single -> main ()
  | Pool pool ->
    let job =
      Mutex.protect pool.mutex (fun () ->
        match pool.command with
        | Stop -> invalid_arg "Search_pool.run: pool is closed"
        | Run _ -> invalid_arg "Search_pool.run: search in progress"
        | Idle previous ->
          let job =
            { generation = previous + 1
            ; helper
            ; remaining = pool.size - 1
            ; failure = None
            }
          in
          pool.command <- Run job;
          Condition.broadcast pool.ready;
          job)
    in
    let result = capture main () in
    Mutex.protect pool.mutex (fun () ->
      while job.remaining > 0 do
        Condition.wait pool.finished pool.mutex
      done;
      pool.command <- Idle job.generation);
    (match result, job.failure with
     | Error (exn, backtrace), _ | Ok _, Some (exn, backtrace) ->
       Printexc.raise_with_backtrace exn backtrace
     | Ok value, None -> value)
;;
