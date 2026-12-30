type path_status =
  | Disabled
  | Unavailable
  | No_tables
  | Ready of int

type wdl =
  | Loss
  | Draw
  | Win

val set_path : string -> path_status
val probe : Position.Position.t -> wdl option

(** The legal moves that keep the best result and, once the fifty-move limit
    matters, approach it fastest. [None] without the distance table. *)
val best_root_moves
  :  Position.Position.t
  -> Types.Types.move list
  -> Types.Types.move list option
