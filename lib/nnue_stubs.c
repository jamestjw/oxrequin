#include <caml/bigarray.h>
#include <caml/mlvalues.h>
#include <stdint.h>
#include <string.h>

#if defined(__x86_64__) && defined(__GLIBC__) && defined(__GNUC__) && !defined(__clang__)
#define NNUE_KERNEL __attribute__((target_clones("avx2", "default"), optimize("O3")))
#elif defined(__aarch64__) && defined(__GNUC__) && !defined(__clang__)
#define NNUE_KERNEL __attribute__((optimize("O3")))
#else
#define NNUE_KERNEL
#endif

CAMLprim value ox_nnue_copy(value acc, value base, value count) {
    int16_t *dest = (int16_t *)Caml_ba_data_val(acc) + Long_val(base);
    memcpy(dest, dest - Long_val(count), Long_val(count) * sizeof(int16_t));
    return Val_unit;
}

CAMLprim NNUE_KERNEL value ox_nnue_edit_row(value acc, value base, value weights,
                                           value row_offset, value signed_width_val) {
    int16_t *restrict dest = (int16_t *)Caml_ba_data_val(acc) + Long_val(base);
    const int16_t *source = (const int16_t *)Caml_ba_data_val(weights) + Long_val(row_offset);
    int signed_width = Long_val(signed_width_val);
    if (signed_width > 0) {
        for (int i = 0; i < signed_width; i++) dest[i] += source[i];
    } else {
        for (int i = 0; i < -signed_width; i++) dest[i] -= source[i];
    }
    return Val_unit;
}

CAMLprim NNUE_KERNEL value ox_nnue_replace_row(value acc, intnat base, value weights,
                                              intnat removed_offset, intnat added_offset,
                                              intnat width) {
    int16_t *restrict dest = (int16_t *)Caml_ba_data_val(acc) + base;
    const int16_t *parent = dest - 2 * width;
    const int16_t *rows = Caml_ba_data_val(weights);
    const int16_t *removed = rows + removed_offset;
    const int16_t *added = rows + added_offset;
    for (intnat i = 0; i < width; i++) dest[i] = parent[i] - removed[i] + added[i];
    return Val_unit;
}

CAMLprim value ox_nnue_replace_row_bc(value *argv, int argn) {
    (void)argn;
    return ox_nnue_replace_row(argv[0], Long_val(argv[1]), argv[2], Long_val(argv[3]),
                               Long_val(argv[4]), Long_val(argv[5]));
}

CAMLprim NNUE_KERNEL value ox_nnue_screlu_dot(value acc, value base,
                                             value weights, value scale_val) {
    const int16_t *x = (const int16_t *)Caml_ba_data_val(acc) + Long_val(base);
    const int16_t *w = Caml_ba_data_val(weights);
    int width = Caml_ba_array_val(weights)->dim[0];
    int scale = Long_val(scale_val);
    int64_t total = 0;
    for (int i = 0; i < width; i++) {
        int a = x[i] < 0 ? 0 : x[i] > scale ? scale : x[i];
        total += (int64_t)(a * a) * w[i];
    }
    return Val_long(total);
}
