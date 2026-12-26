#include <caml/bigarray.h>
#include <caml/mlvalues.h>
#include <stdint.h>
#include <string.h>

#if defined(__x86_64__) && defined(__GLIBC__) && defined(__GNUC__) && !defined(__clang__)
#define NNUE_KERNEL __attribute__((target_clones("avx2", "default"), optimize("O3")))
#else
#define NNUE_KERNEL
#endif

CAMLprim value ox_nnue_copy(value stack, value start, value count) {
    int16_t *dest = (int16_t *)Caml_ba_data_val(stack) + Long_val(start);
    memcpy(dest, dest - Long_val(count), Long_val(count) * sizeof(int16_t));
    return Val_unit;
}

CAMLprim NNUE_KERNEL value ox_nnue_edit(value stack, value start, value weights,
                                       value row, value signed_width) {
    int16_t *restrict dest = (int16_t *)Caml_ba_data_val(stack) + Long_val(start);
    const int16_t *source = (const int16_t *)Caml_ba_data_val(weights) + Long_val(row);
    int n = Long_val(signed_width);
    if (n > 0) {
        for (int i = 0; i < n; i++) dest[i] += source[i];
    } else {
        for (int i = 0; i < -n; i++) dest[i] -= source[i];
    }
    return Val_unit;
}

CAMLprim NNUE_KERNEL value ox_nnue_dot(value stack, value start, value weights,
                                      value row, value limit) {
    const int16_t *x = (const int16_t *)Caml_ba_data_val(stack) + Long_val(start);
    const int16_t *w = (const int16_t *)Caml_ba_data_val(weights) + Long_val(row);
    int n = Caml_ba_array_val(weights)->dim[0] / 771;
    int scale = Long_val(limit);
    int64_t total = 0;
    for (int i = 0; i < n; i++) {
        int a = x[i] < 0 ? 0 : x[i] > scale ? scale : x[i];
        total += (int64_t)(a * a) * w[i];
    }
    return Val_long(total);
}
