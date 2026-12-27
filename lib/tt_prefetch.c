#include <caml/mlvalues.h>

CAMLprim value ox_tt_prefetch(value data, intnat offset) {
    __builtin_prefetch(Bytes_val(data) + offset);
    return Val_unit;
}

CAMLprim value ox_tt_prefetch_bc(value data, value offset) {
    return ox_tt_prefetch(data, Long_val(offset));
}
