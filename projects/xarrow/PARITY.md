# xarrow parity ledger (L1)

Pins and hashes: `reference.lock.json`. Toolchain: pinned `release-8a71ca7db861e02176a6e5151621bd10395ed588` via `.tools/xsh` / `.tools/xsht` only. Normative: Apache Arrow `Columnar.rst` + `format/Schema.fbs` / `format/Message.fbs` / `format/File.fbs` at `76a9290ff3e602f9ce361ba6696f919a0b03583a`.

## Denominator (frozen at L1)

In scope: primitive `int32`, `int64`, `float64`, `bool`, `utf8`; validity bitmaps; schema + record batches; Arrow IPC **stream** writer and reader; slicing; null handling; sum/count. Explicitly excluded at L1: Parquet, dense/sparse unions, compression (LZ4/ZSTD), dictionary encoding, nested types (List/Struct), temporal/decimal/date types, Arrow **file** format, chunked-file footer, extension types, `Utf8View`/`BinaryView`, large-string (`LargeUtf8`) offsets, zero-copy/mmap.

| # | Feature | Required? | Status | Evidence |
|---|---------|-----------|--------|----------|
| 1 | int32 array, validity, little-endian | yes | done | `tests/t_ipc.xsh::roundtrip_int32_with_nulls`, `tests/t_codec.xsh` |
| 2 | int64 array, validity, extremes (min/max) | yes | done | `roundtrip_int64_extremes`, `int64_min/max` |
| 3 | float64 array, validity, IEEE-754 incl. ±inf, NaN, −0.0, subnormal | yes | done | `tests/t_floats.xsh` and `tests/t_codec.xsh`, `roundtrip_float64_values` |
| 4 | bool array, validity | yes | done | `roundtrip_bool_and_utf8` |
| 5 | utf8 array, validity, int32 offsets + data | yes | done | `roundtrip_bool_and_utf8`, golden fixture buffers 5–6 |
| 6 | Schema metadata (FlatBuffers `Schema`/`Field`/`Int`/`FloatingPoint`/`Utf8`/`Bool`) | yes | done | `schema_roundtrip_preserves_fields`; independent Python decode |
| 7 | RecordBatch metadata (`FieldNode`/`Buffer` structs, pre-order buffers) | yes | done | golden fixture; `fixtures/verify.py` asserts nodes/buffers |
| 8 | IPC stream framing (continuation `0xFFFFFFFF`, LE length, 8-byte padding, `bodyLength`) | yes | done | `schema_message_framing`, `verify.py` framing checks |
| 9 | IPC stream writer (schema + batches) | yes | done | `write_stream`, golden fixture SHA-256 `ca7a47f2…` |
| 10 | IPC stream reader (independent re-parse, bounds-checked) | yes | done | `read_stream`, `read_stream_rejects_*` |
| 11 | Slicing (column and batch) | yes | done | `tests/t_types.xsh::slice_*`, `golden_nullable_stream_matches_fixture` |
| 12 | Null handling (null_count, bitmap omission avoided — bitmap always written) | yes | done | all round-trips; `validity_roundtrip` |
| 13 | sum (int, overflow-checked) / count_non_null | yes | done | `sum_int64_*`, `column_null_count_and_non_null` |
| 14 | Empty batch, all-null column, multiple batches | yes | done | `roundtrip_empty_batch`, `roundtrip_all_null_column`, `roundtrip_multiple_batches`, `pyarrow_nullable_sliced_batches` |
| 15 | Invalid input rejection (bad continuation, truncation, node/buffer mismatch, inconsistent node lengths/null counts/buffer extents, out-of-table metadata field offsets) | yes | done | `read_stream_rejects_*`, `decode_record_batch_rejects_*`, `fb_rejects_*`, `write_rejects_invalid_batch` |
| 16 | Cross-language stream | yes | partial | PyArrow 26.0.1 reads and validates the XSH streams, including nullable sliced multi-batch primitive streams with empty/all-null batches, multibyte UTF-8 and negative int64. XSH reads both PyArrow fixtures. Tip and arrow-rs unverified. |
| 17 | arrow-testing corpus | L2 | deferred | Pin recorded; corpus not vendored (needs offline fetch/build decision). |
| 18 | Parquet, unions, compression, dictionaries, nested/temporal | no | excluded | Recorded as L2+ scope, not claimed. |

## Verification summary

- `.tools/xsht check` on the lane: clean (9 files).
- Native tests include five primitive types and nullable fields in the same reference batch.
- Independent oracle: `fixtures/verify.py` (Python stdlib only, written from the pinned `.fbs`/spec text, not from XSH code) decodes `fixtures/expected_stream.hex` and asserts schema fields, node/buffer metadata, and every body buffer byte (validity bits, int/float encodings, Utf8 offsets/data, bool/int64 extremes). `tests/t_golden.xsh` regenerates the stream with the XSH writer and compares its hex to the checked-in fixture byte-for-byte.
- `fixtures/interop.py` checks schema and every value, then independently builds a matching batch. The 800-byte reference stream uses an EOS marker and omitted validity buffers. The native golden test compares both schema and values. This exposed an extra union table, incorrect field and alignment offsets, missing empty type vtables, unpadded metadata length and byte-wide boolean storage.
- `tests/t_ipc.xsh` rejects out-of-range UTF-8 offsets even for null rows.
- Record-batch validation checks node lengths, null counts, alignment, truncation, overlap and body bounds. PyArrow full validation also accepts UTF-8 offsets starting at one with an unused byte before the first string. `decode_utf8_with_unused_prefix` checks the same offsets and values. A logical array can occupy a prefix of a larger physical buffer. The four pinned PyArrow slices in `fixtures/pyarrow-slices.stream` include an empty array with 24 bytes of UTF-8 offsets and two logical int32 values backed by 20 bytes. `tests/t_golden.xsh` checks every decoded value and null. Run `fixtures/interop.py` with the locked wheel to verify both streams byte for byte.
- `fixtures/pyarrow-nullable-slices.stream` adds seven PyArrow-written batches from non-byte-aligned slices of a nullable five-column source: an empty batch, an all-null batch, a multi-byte validity bitmap, multibyte UTF-8 (`héllo`, `日本語`, `😀`, `é`, `ü`, empty string) and negative int64 values including `−2^63`. `golden_nullable_stream_matches_fixture` checks the exact XSH-writer golden `fixtures/expected_nullable_stream.hex`, and `pyarrow_nullable_sliced_batches` checks every decoded value, null count and batch. `fixtures/interop.py` validates the XSH golden from PyArrow and regenerates the PyArrow fixture; both directions passed with the locked wheel. The expanded differential cases exposed no additional codec incompatibility.
- Malformed FlatBuffer metadata rejects vtables or table objects outside the metadata buffer and field offsets/widths that overrun the declared table object (`fb_rejects_field_offset_outside_table_object`, `fb_rejects_field_width_overrunning_table_object`, `fb_rejects_vtable_beyond_metadata`, `read_stream_rejects_schema_field_offset_outside_table_object`). Valid controls (`fb_accepts_valid_table_field`, all round-trips, and the PyArrow fixture) remain accepted.

## Deficiencies found

See `FEEDBACK.md` (6 findings, all reproduced with minimal XSH probes). Most impactful for this lane: `bytes.pack_le`/`unpack_le` are unsigned-only (no signed overload), there is no float packing API, no shift/bitwise operators on `Int`, and no mutable `Bytes` — the codec therefore builds bytes from `List[Int]` via `bytes.from_ints` and packs IEEE-754 binary64 by hand.

## Binary64 decode comparison

The native `binary64_exponent_sweep` test checks both signs, all exponents
and three fractions against arithmetic expectations, including signed
zero, infinity and NaN classification. To repeat the independent timing
and byte comparison, use Python `struct.pack("<Q", (s << 63) | (e << 52) | f)` in nested loops
over both signs, all 2,048 exponent fields and fractions 0, 1 and
2⁵² − 1. Concatenate in that order. Place either `src/codec.xsh` at
`320f56e` or the current module beside this script as `localcodec.xsh`.

```xsh
use localcodec

cli main(input: Path) [fs, error] {
  let data = input.read_bytes()?
  var pos = 0
  while pos < data.len() {
    let v = localcodec.unpack_float64_le(data, pos)?
    print f"{v}"
    pos += 8
  }
}
```

Alternate old/new then new/old for five pairs using the locked tools,
prepared cache off and `/usr/bin/time -l xsh probe.xsh input > output`.
Compare each output byte for byte. Parse each line with Python `float`
and compare `struct.pack("<d", value)` to the input bytes, comparing
NaNs by class only. Both versions matched all 12,288 values. On a busy
M5 Max median retired instructions fell from 31.93 billion to 506 million.
The process includes startup and decimal output. This exponent sweep
does not estimate throughput for typical Arrow tables.

## Signed integer and float encoding benchmark

From the root, `dev/check oracle-xarrow` compares every encoded row with
Python `struct.pack("<qd", ...)`. The same inputs in `dev/check performance`
exercise 64, 512 and 8,192 signed Int64 and Float64 pairs including signed zero,
subnormals and finite extremes. Each run includes hex output. For a
same-runner comparison use `xsh fixtures/encode.xsh 128` in each version
of this lane and alternate versions over five pairs. The [generic packing
candidate](https://github.com/laputa-systems/xsh/pull/932) reduced retired
instructions on macOS arm64 while preserving the full output.
