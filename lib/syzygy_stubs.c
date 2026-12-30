#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>

#if OXREQUIN_FATHOM
#include <tbprobe.h>
#endif

CAMLprim value oxrequin_syzygy_init(value path)
{
#if OXREQUIN_FATHOM
  return Val_int(tb_init(String_val(path)) ? TB_LARGEST : 0);
#else
  (void)path;
  return Val_int(-1);
#endif
}

CAMLprim value oxrequin_syzygy_probe_wdl(value boards, value ep, value white_to_move)
{
#if OXREQUIN_FATHOM
  unsigned wdl = tb_probe_wdl(
    Int64_val(Field(boards, 0)), Int64_val(Field(boards, 1)),
    Int64_val(Field(boards, 2)), Int64_val(Field(boards, 3)),
    Int64_val(Field(boards, 4)), Int64_val(Field(boards, 5)),
    Int64_val(Field(boards, 6)), Int64_val(Field(boards, 7)),
    0, 0, Int_val(ep), Bool_val(white_to_move));

  switch (wdl) {
  case TB_LOSS:
    return Val_int(0);
  case TB_BLESSED_LOSS:
  case TB_DRAW:
  case TB_CURSED_WIN:
    return Val_int(1);
  case TB_WIN:
    return Val_int(2);
  }
#else
  (void)boards;
  (void)ep;
  (void)white_to_move;
#endif
  return Val_int(-1);
}

CAMLprim value oxrequin_syzygy_best_root_moves(
  value boards, value ep, value white_to_move, value rule50, value has_repeated)
{
  CAMLparam5(boards, ep, white_to_move, rule50, has_repeated);
  CAMLlocal1(best);
  best = Atom(0);
#if OXREQUIN_FATHOM
  struct TbRootMoves root;
  if (tb_probe_root_dtz(
        Int64_val(Field(boards, 0)), Int64_val(Field(boards, 1)),
        Int64_val(Field(boards, 2)), Int64_val(Field(boards, 3)),
        Int64_val(Field(boards, 4)), Int64_val(Field(boards, 5)),
        Int64_val(Field(boards, 6)), Int64_val(Field(boards, 7)),
        Int_val(rule50), 0, Int_val(ep), Bool_val(white_to_move),
        Bool_val(has_repeated), true, &root) && root.size > 0) {
    int32_t rank = root.moves[0].tbRank;
    unsigned count = 0;
    for (unsigned i = 1; i < root.size; i++)
      if (root.moves[i].tbRank > rank) rank = root.moves[i].tbRank;
    for (unsigned i = 0; i < root.size; i++)
      if (root.moves[i].tbRank == rank) root.moves[count++] = root.moves[i];
    best = caml_alloc(count, 0);
    for (unsigned i = 0; i < count; i++) Store_field(best, i, Val_int(root.moves[i].move));
  }
#endif
  CAMLreturn(best);
}
