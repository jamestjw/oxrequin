#include <caml/alloc.h>
#include <caml/mlvalues.h>
#include <stdint.h>

_Static_assert(sizeof(value) == 8 && __atomic_always_lock_free(8, 0),
               "The transposition table requires lock-free 64-bit words");

CAMLprim int64_t ox_tt_load(value data, value offset) {
    const int64_t *word = (const int64_t *)(Bytes_val(data) + Long_val(offset));
    return __atomic_load_n(word, __ATOMIC_RELAXED);
}

CAMLprim value ox_tt_store(value data, value offset, int64_t bits) {
    int64_t *word = (int64_t *)(Bytes_val(data) + Long_val(offset));
    __atomic_store_n(word, bits, __ATOMIC_RELAXED);
    return Val_unit;
}

CAMLprim value ox_tt_load_bc(value data, value offset) {
    return caml_copy_int64(ox_tt_load(data, offset));
}

CAMLprim value ox_tt_store_bc(value data, value offset, value bits) {
    return ox_tt_store(data, offset, Int64_val(bits));
}
