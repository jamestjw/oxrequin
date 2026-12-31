# OxRequin `.nnue` binary format

The [engine loader](../lib/nnue.ml) reads a 28-byte header, a matrix of signed
16-bit integers and a final array of signed 32-bit output biases. All integers
are little-endian. Offsets, rows and output indices start at zero. There is no
padding or trailer.

## Header

| Byte offset | Encoding | Field | Accepted values | [Bundled network](../networks/oxrequin.nnue) |
| ---: | --- | --- | --- | --- |
| 0 | 8 ASCII bytes | Format version | See below | `OXNNUE04` |
| 8 | uint32 | Input features | 768 | 768 |
| 12 | uint32 | Hidden width per perspective `W` | 128, 256 or 512 | 512 |
| 16 | uint32 | Accumulator scale `S` | Power of two from 1 to 8192 | 512 |
| 20 | uint32 | Output weight scale | 4096 | 4096 |
| 24 | uint32 | Centipawns per network unit | 200 | 200 |

For example, `read_field 16` reads four bytes at offset 16.
The bundled network stores `00 02 00 00` there, so the scale is `2 × 256 = 512`.
The [Python reader](network.py) uses `struct.Struct("<8s5I")`. The OCaml
loader uses `read_int32_le` for both header fields and signed output biases;
all valid header values fit in a signed 32-bit integer.

The [exporter](network.py) starts at `S = 8192` (2¹³) and halves it until
the input weights, hidden biases and accumulator sums fit in signed 16 bits.
Larger scales preserve finer fractions but leave less room for sums.

The version determines the number of outputs `B`. For a position with `P`
pieces, including both kings, the engine selects one output:

| Version | `B` | Output index |
| --- | ---: | --- |
| `OXNNUE02` | 1 | Always 0 |
| `OXNNUE03` | 8 | `max(0, floor((P - 6) × 8 / 27))` |
| `OXNNUE04` | 27 | `max(0, P - 6)` |

The Python reader also supports `OXNNUE01`, the format of the first network we trained. It has
one output and does not square the activations. The engine accepts only the three versions above.

## Weights and biases

Each matrix row holds `W` consecutive `int16` values. Row `r` starts at byte
`28 + 2 × W × r`. The two perspectives share the input weights and hidden bias.

| Matrix row | Contents | Stored scale |
| --- | --- | --- |
| 0–767 | One row per piece and square | `S` |
| 768 | Initial bias for each hidden neuron | `S` |
| `769 + 2 × i` | Output `i`, side to move (`us`) | 4096 |
| `770 + 2 × i` | Output `i`, opponent (`them`) | 4096 |

The input row is `64 × piece + square`. Number pawns, knights, bishops,
rooks, queens and kings in that order, 0–5 for White and 6–11 for Black.
Squares run from a1 = 0 through h1 = 7 to h8 = 63. For Black's perspective,
swap colors and flip ranks before computing the row.

After **all** output pairs come `B` consecutive `int32` biases, one per
output in index order. Bias `i` is `outputs.(i).bias` in OCaml.

```text
first bias byte = 28 + 2 × W × (769 + 2 × B)
bias i byte     = first bias byte + 4 × i
file size       = first bias byte + 4 × B
```

The loader requires this exact file size. For each hidden neuron, the absolute
bias plus the 32 largest absolute input weights must be at most 32,767 so
the accumulator fits in a signed 16-bit integer.

## Worked example: bundled Test80 network

With `W = 512` and `B = 27`, each row takes 1,024 bytes.

| Section | First byte | Length in bytes |
| --- | ---: | ---: |
| Header | 0 | 28 |
| Input weights | 28 | 786,432 |
| Hidden bias | 786,460 | 1,024 |
| Output weights | 787,484 | 55,296 |
| Output biases | 842,780 | 108 |
| **Total** | | **842,888** |

The starting position has 32 pieces, so it uses output 26. Its `us` and
`them` rows start at bytes 840,732 and 841,756. Its bias starts at byte
842,884 and decodes to 138,002. To check the file size and the last bias,
run this command from the repository root:

```sh
python3 - <<'PY'
from pathlib import Path
from struct import unpack_from

data = Path("networks/oxrequin.nnue").read_bytes()
print(len(data), unpack_from("<i", data, 842884)[0])
PY
```

The [scoring path](architecture.md) clips each accumulator to `[0, S]`
and squares it before multiplying by the output weights. The resulting
dot products have scale `S² × 4096`. Output biases are stored at `S × 4096`,
so the engine multiplies the selected bias by `S` before adding it:

```text
total = bias × S + dot_us + dot_them
centipawns = round(200 × total / (S² × 4096))
```

The score is from the side to move's perspective. Ties round away from zero.
