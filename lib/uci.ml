open Base
module P = Position.Position
module T = Types.Types
module S = Search

let default_depth = 5
let format_move m = if T.move_is_none m then "0000" else T.show_move m

let play_moves pos moves =
  List.fold_result moves ~init:pos ~f:(fun pos word ->
    match
      List.find (Movegen.MoveGen.generate_legal pos) ~f:(fun m ->
        String.equal word (T.show_move m))
    with
    | Some move -> Ok (P.do_move' pos move)
    | None -> Error ("Illegal move " ^ word))
;;

let parse_position args =
  let open Result.Let_syntax in
  let fields, rest =
    List.split_while args ~f:(fun word -> not (String.equal word "moves"))
  in
  let%bind pos =
    match fields with
    | [ "startpos" ] -> Ok P.from_start_pos
    | "fen" :: fen -> P.from_fen (String.concat ~sep:" " fen)
    | _ -> Error "Invalid position"
  in
  let moves = List.drop rest 1 in
  play_moves pos moves
;;

let format_uci_score score =
  if Int.abs score > T.value_mate_in_max_ply
  then (
    let mate_plies = T.value_mate - Int.abs score in
    let mate_moves = (mate_plies + 1) / 2 in
    Printf.sprintf "score mate %d" (if score > 0 then mate_moves else -mate_moves))
  else Printf.sprintf "score cp %d" score
;;

let rec search_depth = function
  | "depth" :: n :: _ ->
    (match Int.of_string_opt n with
     | Some n when n > 0 && n <= T.max_ply -> n
     | _ -> default_depth)
  | _ :: rest -> search_depth rest
  | [] -> default_depth
;;

let format_info ({ depth; score; nodes; nps; tthit; cut; pv; _ } : S.info) =
  Printf.sprintf
    "info depth %d %s nodes %d nps %d tthit %d cut %d pv %s"
    depth
    (format_uci_score score)
    nodes
    nps
    tthit
    cut
    (String.concat ~sep:" " (List.map pv ~f:T.show_move))
;;

let handle_line ~send pos line =
  match Utils.words line with
  | "uci" :: _ ->
    send "id name requin";
    send "id author James Tan";
    send "uciok";
    Some pos
  | "isready" :: _ ->
    send "readyok";
    Some pos
  | "ucinewgame" :: _ -> Some P.from_start_pos
  | "position" :: args ->
    (match parse_position args with
     | Ok next -> Some next
     | Error message ->
       send ("info string " ^ message);
       Some pos)
  | "go" :: args ->
    let on_info info = send (format_info info) in
    let best_move = S.get_best_move ~on_info pos (search_depth args) in
    send ("bestmove " ^ format_move best_move);
    Some pos
  | "quit" :: _ -> None
  | _ -> Some pos
;;

let run () =
  let rec loop pos =
    match Stdlib.read_line () with
    | line ->
      (match handle_line ~send:Stdlib.print_endline pos line with
       | Some next -> loop next
       | None -> ())
    | exception End_of_file -> ()
  in
  loop P.from_start_pos
;;
