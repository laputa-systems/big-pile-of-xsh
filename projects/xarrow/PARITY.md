# xarrow parity ledger (L1)

Pins and hashes: `reference.lock.json`. Toolchain: pinned `release-8a71ca7db861e02176a6e5151621bd10395ed588` via `.tools/xsh` / `.tools/xsht` only. Normative: Apache Arrow `Columnar.rst` + `format/Schema.fbs` / `format/Message.fbs` / `format/File.fbs` at `76a9290ff3e602f9ce361ba6696f919a0b03583a`.

## Denominator (frozen at L1)

In scope: primitive `int32`, `int64`, `float64`, `bool`, `utf8`; validity bitmaps; schema + record batches; Arrow IPC **stream** writer and reader; slicing; null handling; sum/count. Explicitly excluded at L1: Parquet, dense/sparse unions, compression (LZ4/ZSTD), dictionary encoding, nested types (List/Struct), temporal/decimal/date types, Arrow **file** format, chunked-file footer, extension types, `Utf8View`/`BinaryView`, large-string (`LargeUtf8`) offsets, zero-copy/mmap.

| # | Feature | Required? | Status | Evidence |
|---|---------|-----------|--------|----------|
| 1 | int32 array, validity, little-endian | yes | done | `tests/t_ipc.xsh::roundtrip_int32_with_nulls`, `tests/t_codec.xsh` |
| 2 | int64 array, validity, extremes (min/max) | yes | done | `roundtrip_int64_extremes`, `int64_min/max` |
| 3 | float64 array, validity, IEEE-754 incl. ±inf, NaN, −0.0, subnormal | yes | done | `tests/t_floats.xsh` (10 vectors), `roundtrip_float64_values` |
| 4 | bool array, validity | yes | done | `roundtrip_bool_and_utf8` |
| 5 | utf8 array, validity, int32 offsets + data | yes | done | `roundtrip_bool_and_utf8`, golden fixture buffers 5–6 |
| 6 | Schema metadata (FlatBuffers `Schema`/`Field`/`Int`/`FloatingPoint`/`Utf8`/`Bool`) | yes | done | `schema_roundtrip_preserves_fields`; independent Python decode |
| 7 | RecordBatch metadata (`FieldNode`/`Buffer` structs, pre-order buffers) | yes | done | golden fixture; `fixtures/verify.py` asserts nodes/buffers |
| 8 | IPC stream framing (continuation `0xFFFFFFFF`, LE length, 8-byte padding, `bodyLength`) | yes | done | `schema_message_framing`, `verify.py` framing checks |
| 9 | IPC stream writer (schema + batches) | yes | done | `write_stream`, golden fixture SHA-256 `786bc308…` |
| 10 | IPC stream reader (independent re-parse, bounds-checked) | yes | done | `read_stream`, `read_stream_rejects_*` |
| 11 | Slicing (column and batch) | yes | done | `tests/t_types.xsh::slice_*` |
| 12 | Null handling (null_count, bitmap omission avoided — bitmap always written) | yes | done | all round-trips; `validity_roundtrip` |
| 13 | sum (int, overflow-checked) / count_non_null | yes | done | `sum_int64_*`, `column_null_count_and_non_null` |
| 14 | Empty batch, all-null column, multiple batches | yes | done | `roundtrip_empty_batch`, `roundtrip_all_null_column`, `roundtrip_multiple_batches` |
| 15 | Invalid input rejection (bad continuation, truncation, node/buffer mismatch) | yes | done | `read_stream_rejects_*`, `write_rejects_invalid_batch` |
| 16 | Cross-language oracle (PyArrow / arrow-rs reading XSH-written IPC) | yes (L1 goal) | **blocker** | No PyArrow (no `pip`), no cached arrow crates, no offline arrow-rs build admitted. Qualified instead against pinned spec text + independent Python decoder (`fixtures/verify.py`). See below. |
| 17 | arrow-testing corpus | L2 | deferred | Pin recorded; corpus not vendored (needs offline fetch/build decision). |
| 18 | Parquet, unions, compression, dictionaries, nested/temporal | no | excluded | Recorded as L2+ scope, not claimed. |

## Verification summary

- `.tools/xsht check` on the lane: clean (9 files).
- `.tools/xsht test`: **49 passed, 0 failed, 0 skipped** (t_codec 18, t_floats 6, t_ipc 13, t_types 11, t_golden 1).
- Independent oracle: `fixtures/verify.py` (Python stdlib only, written from the pinned `.fbs`/spec text, not from XSH code) decodes `fixtures/expected_stream.hex` and asserts schema fields, node/buffer metadata, and every body buffer byte (validity bits, int/float encodings, Utf8 offsets/data, bool/int64 extremes). `tests/t_golden.xsh` regenerates the stream with the XSH writer and compares its hex to the checked-in fixture byte-for-byte.
- No foreign oracle binary was run. This is the honest L1 qualification boundary: layout is spec-verified, not foreign-implementation-verified. Do not claim PyArrow/arrow-rs interop until an admitted oracle is built and run.
- `tests/t_ipc.xsh::decode_utf8_rejects_invalid_offsets_for_null_values` checks that null rows cannot hide offsets beyond the data buffer. PyArrow is unavailable in the current Python environment; bidirectional independent IPC qualification remains open.

## Deficiencies found

See `FEEDBACK.md` (6 findings, all reproduced with minimal XSH probes). Most impactful for this lane: `bytes.pack_le`/`unpack_le` are unsigned-only (no signed overload), there is no float packing API, no shift/bitwise operators on `Int`, and no mutable `Bytes` — the codec therefore builds bytes from `List[Int]` via `bytes.from_ints` and packs IEEE-754 binary64 by hand.
