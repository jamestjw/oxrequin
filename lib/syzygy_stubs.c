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
