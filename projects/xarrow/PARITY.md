# xarrow parity ledger (L1)

**Accepted 2026-12-25 on XSH `93f6b993`; from here on maintained on demand.** Core: every row below that is not excluded. Local use: `demo/group.xsh` groups a stream. Limits: A stream or file is held whole. The largest table tested has 1,000,000 rows and took 471 MB, so the 10,000,000 records that the roadmap names for A3 were not run.

Pins and hashes: `reference.lock.json`. Toolchain from the [root lock](../../sources.lock.json). Normative: Apache Arrow `Columnar.rst` + `format/Schema.fbs` / `format/Message.fbs` / `format/File.fbs` at `76a9290ff3e602f9ce361ba6696f919a0b03583a`.

## Denominator (frozen at L1)

In scope: primitive `int32`, `int64`, `float64`, `bool`, `utf8`; validity bitmaps; schema + record batches; Arrow IPC **stream** writer and reader; slicing; null handling; sum/count. `date32` and `timestamp` joined on 2026-12-22 as the first L2 type family, and the types and the file format of rows 21 to 25 later that day. Excluded: Parquet, dense/sparse unions, compression (LZ4/ZSTD), interval, decimal, `null` and `float16` types, maps, fixed-size lists, run-end encoding, extension types, `Utf8View`/`BinaryView`, large-string (`LargeUtf8`) offsets, zero-copy/mmap.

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
| 16 | Cross-language stream | yes | done | PyArrow 26.0.1, the independent implementation the roadmap asks for, reads and validates what XSH writes, and XSH reads what PyArrow writes: [comparison](#other-types-and-the-file-format). arrow-rs and an unreleased Arrow are not built. |
| 17 | arrow-testing corpus | L2 | done | `dev/oracle xarrow`, [corpus](#arrow-testing-corpus) |
| 18 | Parquet, unions, compression, intervals, decimals, maps, large and view types | no | excluded | Recorded as L2+ scope, not claimed. |
| 19 | `date32`; `timestamp` in s, ms, us and ns, with and without a zone | L2 | done | `tests/t_temporal.xsh`, [temporal comparison](#date32-and-timestamp) |
| 20 | Explicit errors for types and field parameters outside the scope | yes | done | `fixtures/rejected.tsv`, `rejects_malformed_and_unsupported_streams` |
| 21 | int8, int16, uint8 to uint64, float32, date64, time32, time64, duration | L2 | done | `tests/t_values.xsh`, [comparison](#other-types-and-the-file-format) |
| 22 | binary, fixed-size binary | L2 | done | same |
| 23 | list and struct, up to 31 of them around a flat field, sliced, with nulls and unused child values | L2 | done | same |
| 24 | dictionary-encoded utf8: any index type, deltas, replacement | L2 | read only | same; a write is refused, `types.plain_batch` turns it into strings |
| 25 | IPC file format | L2 | done | same; the writer names no dictionaries, because it writes none |
| 26 | filter, take, minimum and maximum | L2 | done | `src/compute.xsh`, `tests/t_compute.xsh`, [comparison](#filter-take-minimum-and-maximum) |
| 27 | Grouped count, null count, sum and mean | L2 | done | `src/aggregate.xsh`, [comparison](#group-by-demo) |

## Verification summary

- `xsht check` on the lane is clean (20 files) and all 98 tests pass.
- Native tests include five primitive types and nullable fields in the same reference batch.
- Independent oracle: `fixtures/verify.py` (Python stdlib only, written from the pinned `.fbs`/spec text, not from XSH code) decodes `fixtures/expected_stream.hex` and asserts schema fields, node/buffer metadata, and every body buffer byte (validity bits, int/float encodings, Utf8 offsets/data, bool/int64 extremes). `tests/t_golden.xsh` regenerates the stream with the XSH writer and compares its hex to the checked-in fixture byte-for-byte.
- `fixtures/interop.py` checks schema and every value, then independently builds a matching batch. The 800-byte reference stream uses an EOS marker and omitted validity buffers. The native golden test compares both schema and values. This exposed an extra union table, incorrect field and alignment offsets, missing empty type vtables, unpadded metadata length and byte-wide boolean storage.
- `tests/t_ipc.xsh` rejects out-of-range UTF-8 offsets even for null rows.
- Record-batch validation checks node lengths, null counts, alignment, truncation, overlap and body bounds. PyArrow full validation also accepts UTF-8 offsets starting at one with an unused byte before the first string. `decode_utf8_with_unused_prefix` checks the same offsets and values. A logical array can occupy a prefix of a larger physical buffer. The four pinned PyArrow slices in `fixtures/pyarrow-slices.stream` include an empty array with 24 bytes of UTF-8 offsets and two logical int32 values backed by 20 bytes. `tests/t_golden.xsh` checks every decoded value and null. Run `fixtures/interop.py` with the locked wheel to verify both streams byte for byte.
- `fixtures/pyarrow-nullable-slices.stream` adds seven PyArrow-written batches from non-byte-aligned slices of a nullable five-column source: an empty batch, an all-null batch, a multi-byte validity bitmap, multibyte UTF-8 (`héllo`, `日本語`, `😀`, `é`, `ü`, empty string) and negative int64 values including `−2^63`. `golden_nullable_stream_matches_fixture` checks the exact XSH-writer golden `fixtures/expected_nullable_stream.hex`, and `pyarrow_nullable_sliced_batches` checks every decoded value, null count and batch. `fixtures/interop.py` validates the XSH golden from PyArrow and regenerates the PyArrow fixture; both directions passed with the locked wheel. The expanded differential cases exposed no additional codec incompatibility.
- Malformed FlatBuffer metadata rejects vtables or table objects outside the metadata buffer and field offsets/widths that overrun the declared table object (`fb_rejects_field_offset_outside_table_object`, `fb_rejects_field_width_overrunning_table_object`, `fb_rejects_vtable_beyond_metadata`, `read_stream_rejects_schema_field_offset_outside_table_object`). Valid controls (`fb_accepts_valid_table_field`, all round-trips, and the PyArrow fixture) remain accepted.

## Deficiencies found

The [original findings](FEEDBACK.md) led to signed field and float conversions. The encoder and decoder now use XSH byte primitives. Bitmap decoding uses nonnegative masks.

## Date32 and timestamp

`fixtures/interop.py` writes `fixtures/pyarrow-temporal.stream`, six slices (one empty, one all null) of a date32 column and five timestamp columns: seconds and nanoseconds without a zone, milliseconds in `UTC`, microseconds in `America/New_York` and nanoseconds at `+05:30`. The values include both ends of each integer range. The native test checks every decoded value against literals. The oracle also has XSH read that stream and write it again, then PyArrow validates the result and compares schema and values.

A value is the raw count since 1970-01-01. The zone is text that is carried unchanged; xarrow does not look it up or convert civil time. An empty zone reads as no zone, as in PyArrow, and is refused on write.

`fixtures/rejected.tsv` holds 82 streams from PyArrow, most with one value changed, and records whether PyArrow's full validation rejects each. XSH rejects all of them and the native test checks each message. PyArrow rejects 48. The others are valid Arrow that xarrow does not support, or damage that PyArrow lets through: a timestamp or duration unit of 4, a zone that is not UTF-8, a null count that contradicts the bitmap, a schema marked with another byte order, child fields under an integer, and a metadata length that is not a multiple of 8. Nine streams that this list held while their types were unsupported (date64, time32, duration, unsigned integers, float32, list, dictionary) are now read and compared below. Of the unsupported ones, three concern framing and versions, not types:

- V4 metadata, written before Arrow 1.0. Only V5 is read, in the schema and in every batch.
- Legacy framing without the `0xFFFFFFFF` continuation marker, written before Arrow 0.15.
- The 4-byte legacy end marker. A stream must end with the 8-byte marker or with its last message.

As in PyArrow, bytes after the end marker are ignored, and an empty utf8 column may have an offsets buffer of no bytes. `fixtures/interop.py` compares both, and `read_stream_ignores_bytes_after_the_end_marker` and `decode_empty_utf8_without_offsets` test them natively.

A FlatBuffers offset below 4 and a string without its zero byte are damage. The reader once accepted both, so a damaged zone was lost or shortened and a damaged field name became empty. It also ignored the metadata version of a batch.

That list exposed two defects in the earlier reader. It ignored `Int.is_signed`, so a uint32 value of 4000000000 was returned as a negative number, and it ignored `FloatingPoint.precision`, so an empty float32 column was read as float64. It also failed on dictionary, float32 and compressed streams only by accident, with misleading messages. Custom metadata, extension type names included, is still dropped without an error.

## Other types and the file format

`fixtures/interop.py` makes 83 tables with a fixed seed: three with every flat type and its extreme values, and 80 with random types, up to four levels of lists and structs, no, some or only nulls, unused values before, after and under null lists, and slices at offsets that are not multiples of eight. Each table is one stream and one file, both with the same four batches: the table, two slices and an empty batch. Seven more inputs hold dictionary deltas (a stream and a file), replaced dictionaries, a null inside a dictionary, two dictionaries, 31 nested lists and uint8 indices up to 255.

- Read: `fixtures/show.xsh` prints every value XSH decoded, and the script prints the same text from PyArrow. This compares values, not rewritten bytes, so a uint32 read as an int32 would show. 12,978 column values (rows times columns; a list or struct counts as one) in 677 batches from 173 streams and files. The text does not show index types or the ordered flag; `dictionary_encoding_parameters` checks those in PyArrow's bytes, and `dictionary_index_sign_follows_its_type` reads 8- and 16-bit indices against dictionaries so large that a wrong sign would give a valid index.
- Write: XSH writes each input again as a stream and as a file. PyArrow validates it fully and compares schema and values: 346 streams and files. Dictionary-encoded columns are compared as strings.
- Damage: 4,000 copies of small streams and files with one to three bytes changed, some cut short. PyArrow refuses 3,199 and XSH refuses all of these. PyArrow accepts 801. XSH reads 548 of them, always with the same values, and refuses 253. The printed list gives its reasons; most are buffer extents outside the body or overlapping ones, which PyArrow does not check for buffers it does not use. While writing this, three further seeds of 6,000 copies each gave no input that PyArrow refuses and XSH accepts.

This comparison found four defects while the reader was being extended, all fixed. The reader did not check the alignment of FlatBuffers offsets, the type tables of types without parameters, or damaged custom metadata, and it refused an empty slice of a list column whose only offset lies past its empty child, which PyArrow writes.

What the reader refuses and why:

- Offsets that decrease, start below 0 or pass the end of the data or child, and buffers too short for the length, as PyArrow does.
- A time outside a day and a date64 that is not a whole number of days, as PyArrow's full validation does. The writer refuses them too.
- A null count that differs from the bitmap. PyArrow accepts it.
- A struct child with another length than the struct. PyArrow accepts a longer one.
- More than 31 levels of lists and structs around a flat field, which is itself the 32nd level that `MAX_DEPTH` counts. PyArrow reads the 60 levels of the test stream.
- Metadata whose length is not a multiple of 8, which the format requires. PyArrow reads such a stream with the body right after the metadata and refuses such a file. Until 2026-12-22 the reader rounded the length up and could return wrong values.
- Custom metadata with an entry that has no key or no value, as PyArrow does.
- A batch with rows but no columns. PyArrow keeps its row count.
- A schema with more fields than one for each eight bytes of metadata. FlatBuffers tables can be shared, so 24 small tables can describe 2^24 fields. Names, zones and custom metadata can be shared too: each 128 bytes of text and each custom metadata entry counts as a field. A schema that repeats a long text for many fields is therefore refused, and one that shares nothing never is. PyArrow has no such limit. A 48 KB schema of 4,000 fields with one 16,000-byte name used to take 97 MB; it is now refused at 34 MB, about what starting the program takes.
- File blocks that together are longer than the file, for the same reason.
- A dictionary index outside the dictionary, a delta without a dictionary, and in a file a dictionary given twice.

The writer refuses values outside the integer type and finite values too large for float32; other floats are rounded to the nearest float32. NaN is written with one bit pattern.

## arrow-testing corpus

`dev/oracle xarrow` downloads the pinned [arrow-testing](https://github.com/apache/arrow-testing) archive, and `fixtures/interop.py` has XSH and PyArrow read all 319 files under `data/arrow-ipc-file` and `data/arrow-ipc-stream`. The integration files were written by Arrow 0.14.1 to 21.0.0, and the others once broke the C++ reader.

- 44 are read by both with the same values.
- 149 are refused by both: 133 fuzz inputs, and 16 integration files whose dates or decimals fail PyArrow's full validation.
- 126 are refused by XSH alone, always for something listed as excluded: 54 for a type, 39 for big-endian data, 10 for V4 metadata, 7 for the framing before 0.15, 8 for compression and 8 for a dictionary of something other than strings. The script fails on any other reason.
- None that PyArrow refuses is accepted.

## Filter, take, minimum and maximum

`src/compute.xsh` picks rows of any column, nested ones included. A null position gives a null row, a null in a filter mask drops the row, and a position outside the column or a mask of another length is an error. `min_max` takes numbers, dates, times and durations. It skips nulls and NaN, is NaN when a column holds only NaN, is null when it holds only nulls or nothing, and orders `uint64` as unsigned.

The rules are PyArrow's defaults. `fixtures/interop.py` compares `take`, `filter` and `min_max` on 166 batches of the random tables above, with repeated, reordered and null positions. PyArrow has no `min_max` for durations, so times are compared as integers there. It has one for strings and booleans, which xarrow leaves out.

## Group-by demo

`demo/group.xsh` reads a stream and prints rows, nulls, sum and mean of an integer column for each string of a key column, which may be dictionary-encoded or hold nulls. `fixtures/interop.py` compares it with PyArrow's `group_by` on 42 generated two-batch tables of 0 to 100,000 rows with int8, uint32, int64 and uint64 values: 14,502 groups, every number equal, the mean to the last bit. A sum that overflows is an error where PyArrow wraps around, and so is a uint64 value from 2^63 on.

Measured on 2026-12-22 on the shared four-core Linux x86_64 VM with `fefd5975` and the prepared cache off, with other work running, so the times are indicative only. Instructions come from callgrind and include start-up: 312 M for decoding the seven-column table with no rows and 296 M for the demo on an empty stream. Peak RSS comes from `/usr/bin/time`; an empty run needs 38 MB. The table is the one described below. The demo reads a string key with 1,000 groups and an int64 value.

| | Instructions, 10,000 rows | 100,000 rows | Per row, both sizes | Peak RSS, 100,000 | User time, 100,000 |
|---|---:|---:|---:|---:|---:|
| decode the table (7 cells a row) | 2,361 M | 20,774 M | 205,000 | 69 MB | 2.3 s |
| encode it, building included | 3,085 M | 27,927 M | | 84 MB | 2.7 s |
| build it | 845 M | 6,483 M | | 60 MB | 1.3 s |
| encode without building | | | 213,000 to 214,000 | | |
| demo: decode two columns and group | 1,326 M | 10,024 M | 97,000 to 103,000 | 47 MB | 1.1 s |
| of which decode | 991 M | 7,274 M | | 46 MB | 0.8 s |
| demo less decode | 335 M | 2,751 M | 28,000 to 34,000 | | |

One column of 10,000 values, one in seven null, start-up included: int16 478 M, uint64 564 M, float32 569 M, binary 693 M, dictionary strings 744 M, a list of 0 to 3 int32 1,040 M, a struct of int32 and utf8 1,129 M.

## Table workload

`fixtures/table.xsh` builds a table of seven nullable columns (int32, int64, float64, bool, utf8, date32, timestamp) from formulas that `fixtures/interop.py` repeats. For 0, 1, 1,000, 10,000 and 100,000 rows PyArrow compares every value of the stream XSH writes and of its own stream after XSH decodes and rewrites it. From 1,000 rows it also compares the sum and non-null count of both integer columns, for the whole table and for a slice of half of it, and every value of that slice written by XSH.

`sum_int64` fails on signed overflow. PyArrow's `sum` wraps. The workload stays below the limit.

Measured on 2026-12-22 on a shared four-core Linux x86_64 VM with `fefd5975` and the prepared cache off. Instructions come from callgrind and include 122 million of startup. Allocation is the traffic `xsht runtime-stats` reports for `execution`, not live memory. RSS and user time come from `/usr/bin/time`; the machine was busy, so the times are indicative only. `encode` includes building the table and `decode` includes reading the file, which the `build` and `load` rows show alone. The 100,000-row stream is 4.5 MB.

The figures below are from before the other types were added; the first table above has newer ones for the same workload.

| `fixtures/table.xsh` | Instructions, 10,000 rows | Allocated, 10,000 | Allocated, 100,000 | Peak RSS, 100,000 | User time, 100,000 |
|---|---:|---:|---:|---:|---:|
| `build` | 751 M | 4 MB | 34 MB | 52 MB | 0.6 s |
| `encode` | 3,132 M | 104 MB | 960 MB | 77 MB | 3.1 s |
| `load` | 122 M | under 1 MB | 4 MB | 33 MB | 0.03 s |
| `decode` | 2,705 M | 99 MB | 960 MB | 63 MB | 2.6 s |
| `total` | 2,921 M | 100 MB | 974 MB | 63 MB | 2.9 s |
| `slice` (half) | 4,046 M | 154 MB | 1,445 MB | 67 MB | 4.1 s |

From 1,000 to 10,000 rows encoding costs 230,000 instructions per row of seven cells and decoding 252,000. Allocation grows linearly to 100,000 rows. A 100,000-row run was not counted under callgrind. The same comparison run once at 1,000,000 rows also matched, the largest table tested. It took 181 s with an oracle copy whose row list was changed, and its largest process, XSH or Python, peaked at 471 MB. It is not part of `dev/oracle`.

Where it goes, for decoding:

- Every number costs one `bytes.unpack_signed` or `unpack_float` call. One call executes 15,800 or 17,600 instructions and allocates 1,136 or 1,240 bytes to return eight. A row needs about 6.5 calls, so they account for about 40% of the instructions and 750 of the 960 MB. `byte_at` costs 1,100 instructions and allocates nothing. See [finding 7](FEEDBACK.md#7-each-bytes-packunpack-call-allocates-about-a-kilobyte).
- Bitmaps cost 160 bytes of allocation per cell, a sum 32 and a list slice 24.
- Bytes slices do not copy: taking 155,000 bytes allocates 32. The payload is copied once, from the file into `Bytes`, and then each cell becomes a list value. That is a conversion of every cell, not a view of the buffer.

Encoding packs each cell into its own `Bytes` value (13,500 instructions, 1,064 bytes for an integer), and then copies the payload four times with `bytes.concat`: column, body, message and stream. Those four copies are 18 MB of the 960 MB.

Two costs were this library's own. The first version of the workload spent 5,637 M instructions on `encode` and 6,601 M on `decode` at 10,000 rows, because the bitmap codec recomputed powers of two for every bit and each column's nulls were counted twice on write. Walking the bitmap once and counting once gives the numbers above with the same bytes. FlatBuffers metadata copies its whole byte list on each append. The 936-byte stream of the seven-column table with no rows allocated 16 MB; appending words in one step left 6.7 MB.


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
of this lane and alternate versions over five pairs. The [released packing
primitives](https://github.com/laputa-systems/xsh/pull/932) reduced retired
instructions on macOS arm64 while preserving the full output.
