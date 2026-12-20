# xarrow → XSH feedback

All findings below were reproduced against the pinned toolchain (`release-8a71ca7db861e02176a6e5151621bd10395ed588`, `.tools/xsh` / `.tools/xsht`, aarch64-apple-darwin) on 2026-12-20. No upstream issue was filed from this lane; entries are deduplicated against each other and recorded here for the producer owner. Workarounds used by xarrow are in `src/codec.xsh` and `src/fb.xsh`.

## 1. `bytes.pack_le` / `unpack_le` reject negative values (unsigned-only)

- **Expected:** `bytes.pack_le(-1, 4)` packs `ffffffff` (two's-complement LE), as `bytes.unpack_le` docs say "the selected signedness is explicit".
- **Observed:** `bytes.pack_le(-1, 4)?` fails at runtime: `bytes-pack: value does not fit in requested width`. `bytes.unpack_le` of `ff` returns `255`, never `-1`, and there is no `signed:` named parameter (check error `unknown named parameter 'signed'`). All positive-width packing is unsigned-only; `pack_le(4294967295, 4)` works, `pack_le(-1, 4)` does not.
- **Repro:** `let b = bytes.pack_le(-1, 4)?` (see probe `p24` in L0 notes; also `tests/t_codec.xsh::int32_out_of_range` for the boundary).
- **Classification:** bug (missing signedness), severity: high for binary-format work.
- **Workaround:** hand-rolled `floor_div`/`mod_floor` packing in `src/codec.xsh` (`pack_int32_le`/`pack_int64_le`); `bytes.unpack_le` is used only for unsigned framing fields.

## 2. No float packing API

- **Expected:** a `bytes.pack_float(data, format, endian)` counterpart to `bytes.unpack_float` (which exists and works: `bytes.unpack_float(b, 0, "binary32", "little")`).
- **Observed:** only `bytes.unpack_float` exists. There is no way to serialize a `Float` without computing its IEEE-754 bit pattern by hand.
- **Repro:** `bytes.pack_float(...)` → `unknown method/function` at check time; the only float→bytes path is `float_to_bits_i64` + `pack_int64_le` in `src/codec.xsh`.
- **Classification:** feature gap, severity: high for binary formats.
- **Workaround:** only the encoder still constructs the binary64 representation. The reader uses `bytes.unpack_float`. See the differential workload in `PARITY.md`. Remove the encoder when a qualified packing API covers the same vectors.

## 3. No shift or bitwise operators on `Int`

- **Expected:** `<<`, `>>`, `&`, `|`, `^` on `Int` (or at least shift helpers), needed for bitmaps and binary codecs.
- **Observed:** `1 << 3` is a parse error (`expected expression`); `12 & 10` / `12 | 10` fail with `check.set-operator: '&' requires two sets, not Int`. Only `Int.bit_and` / `bit_or` / `clear_bits` exist, and they require non-negative operands (contract: "Both operands must be non-negative"), so sign handling and shifts must be emulated.
- **Repro:** see L0 probes `p9`/`q6`.
- **Classification:** feature gap, severity: medium (workaround exists via `* 256` / division loops, but every codec pays for it).
- **Workaround:** byte extraction by `mod_floor`/`floor_div` over 256; `pow2` loop for bitmap masks.

## 4. `Int` arithmetic traps on overflow; `Int` is 64-bit signed only

- **Expected:** documented overflow behavior (trap vs wrap) and a signed 64-bit story for Arrow's `int64`.
- **Observed:** `9223372036854775807 + 1` traps at runtime (`integer overflow`); `18446744073709551615` is rejected at check time (`int-literal: outside the 64-bit signed range`). `UInt` exists only as a type annotation in some signatures (e.g. `unpack_le` offset is `UInt`), not as a general unsigned arithmetic type with literals.
- **Repro:** L0 probe `q10` (traps on `m + 1`).
- **Classification:** behavior note / feature gap (no unsigned integer type), severity: medium for binary formats (unsigned 32/64 values must be represented as signed `Int` with manual range checks, as in `pack_u32_le`).
- **Workaround:** explicit range checks before packing; all "unsigned" quantities are stored as signed `Int` and validated.

## 5. No mutable `Bytes` / no byte assignment

- **Expected:** a way to patch a byte at an offset in an existing `Bytes` (FlatBuffers vtables, IPC padding).
- **Observed:** `Bytes` has no index assignment, no `set_byte`/`write_byte` method; `bytes.zero_at` / `bytes.write_at` operate on files, not buffers. `Bytes.byte_at` returns `Int?` (null out of range), and `Bytes.slice`/`[a..b]` copy.
- **Repro:** L0 probe `p2` (`b[0]` fails: `indexing requires List or Record`).
- **Classification:** feature gap, severity: medium. The FlatBuffers builder therefore accumulates `List[Int]` and converts once with `bytes.from_ints`.
- **Workaround:** `List[Int]` builder in `src/fb.xsh`; all patching done on the list, then one conversion.

## 6. `print $expr` and `??` have surprising check-time restrictions in hot paths

- **Expected:** `print $lst[1]` and `print $value ?? fallback` to display values.
- **Observed:** `print $lst[1]` fails (`argv-conversion: value of type List[Int] cannot convert to one command word`) — the `$` shorthand applies to the whole indexed expression, not the element; `print $opt ?? 0.0` fails (`display-conversion: value of type Float? cannot be displayed`). Bindings must be introduced first (`let v = lst[1]; print $v`).
- **Repro:** L0 probes `p2`/`p4`/`q8`.
- **Classification:** tooling/ergonomics, severity: low (tests bind first).
- **Workaround:** bind to a `let` before printing; no workaround needed in production code (no `print` there).

## Not deficiencies (verified working)

- `bytes.unpack_float` with `binary32`/`binary64` + `little`/`big` decodes correctly (verified against known bit patterns: 1.0 = `0x3ff0000000000000`, 1.5 = `0x3ff8000000000000`).
- `bytes.unpack_le` accepts an explicit `offset:` named argument and errors (does not read past end) when the value extends past the buffer.
- `Path.write(Bytes)` / `Path.read_bytes()` round-trip arbitrary bytes; `bytes.concat` preserves order; list `+=`, index assignment on `List`, and `match` on enum payloads all work as documented.
- `Float.floor()`/`ceil()`/`round()` return `Result[Int]` and reject non-finite values; `1.0 / 0.0` yields `Infinity`, `0.0 / 0.0` yields `NaN`, `1.0 / -0.0` yields `-Infinity` (IEEE-754 semantics relied on by the codec).
