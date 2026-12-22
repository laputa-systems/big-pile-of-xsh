# xarrow → XSH feedback

All findings below were reproduced against the pinned toolchain (`release-8a71ca7db861e02176a6e5151621bd10395ed588`, `.tools/xsh` / `.tools/xsht`, aarch64-apple-darwin) on 2026-12-20. No upstream issue was filed from this lane; entries are deduplicated against each other and recorded here for the producer owner. Workarounds used by xarrow are in `src/codec.xsh` and `src/fb.xsh`.

## 1. `bytes.pack_le` / `unpack_le` reject negative values (unsigned-only)

- **Expected:** `bytes.pack_le(-1, 4)` packs `ffffffff` (two's-complement LE), as `bytes.unpack_le` docs say "the selected signedness is explicit".
- **Observed:** `bytes.pack_le(-1, 4)?` fails at runtime: `bytes-pack: value does not fit in requested width`. `bytes.unpack_le` of `ff` returns `255`, never `-1`, and there is no `signed:` named parameter (check error `unknown named parameter 'signed'`). All positive-width packing is unsigned-only; `pack_le(4294967295, 4)` works, `pack_le(-1, 4)` does not.
- **Repro:** `let b = bytes.pack_le(-1, 4)?` (see probe `p24` in L0 notes; also `tests/t_codec.xsh::int32_out_of_range` for the boundary).
- **Classification:** bug (missing signedness), severity: high for binary-format work.
- **Resolved in 867789772** with `bytes.pack_signed` and `bytes.unpack_signed`. Removed the `floor_div` and `mod_floor` helpers.

## 2. No float packing API

- **Expected:** a `bytes.pack_float(data, format, endian)` counterpart to `bytes.unpack_float` (which exists and works: `bytes.unpack_float(b, 0, "binary32", "little")`).
- **Observed:** only `bytes.unpack_float` exists. There is no way to serialize a `Float` without computing its IEEE-754 bit pattern by hand.
- **Repro:** `bytes.pack_float(...)` → `unknown method/function` at check time; the only float→bytes path is `float_to_bits_i64` + `pack_int64_le` in `src/codec.xsh`.
- **Classification:** feature gap, severity: high for binary formats.
- **Resolved in 867789772** with `bytes.pack_float`. The reader uses `bytes.unpack_float`.

## 3. No shift or bitwise operators on `Int`

- **Expected:** `<<`, `>>`, `&`, `|`, `^` on `Int` (or at least shift helpers), needed for bitmaps and binary codecs.
- **Observed:** `1 << 3` is a parse error (`expected expression`); `12 & 10` / `12 | 10` fail with `check.set-operator: '&' requires two sets, not Int`. Only `Int.bit_and` / `bit_or` / `clear_bits` exist, and they require non-negative operands (contract: "Both operands must be non-negative"), so sign handling and shifts must be emulated.
- **Repro:** see L0 probes `p9`/`q6`.
- **Classification:** feature gap, severity: medium (workaround exists via `* 256` / division loops, but every codec pays for it).
- **Current use** — bitmap decoding uses `bit_and` on nonnegative bytes.

## 4. `Int` arithmetic traps on overflow; `Int` is 64-bit signed only

- **Expected:** documented overflow behavior (trap vs wrap) and a signed 64-bit story for Arrow's `int64`.
- **Observed:** `9223372036854775807 + 1` traps at runtime (`integer overflow`); `18446744073709551615` is rejected at check time (`int-literal: outside the 64-bit signed range`). `UInt` exists only as a type annotation in some signatures (e.g. `unpack_le` offset is `UInt`), not as a general unsigned arithmetic type with literals.
- **Repro:** L0 probe `q10` (traps on `m + 1`).
- **Classification:** behavior note / feature gap (no unsigned integer type), severity: medium for binary formats (unsigned 32/64 values must be represented as signed `Int` with manual range checks, as in `pack_u32_le`).
- **Workaround:** explicit range checks before packing; all "unsigned" quantities are stored as signed `Int` and validated.

## 5. No mutable `Bytes` / no byte assignment

- **Expected:** a way to patch a byte at an offset in an existing `Bytes` (FlatBuffers vtables, IPC padding).
- **Observed:** `Bytes` has no index assignment, no `set_byte`/`write_byte` method; `bytes.zero_at` / `bytes.write_at` operate on files, not buffers. `Bytes.byte_at` returns `Int?` (null out of range). An earlier version of this note said that `[a..b]` copies. On `fefd5975` it does not: slicing 155,000 bytes allocates 32 bytes.
- **Repro:** L0 probe `p2` (`b[0]` fails: `indexing requires List or Record`).
- **Classification:** feature gap, severity: medium. The FlatBuffers builder therefore accumulates `List[Int]` and converts once with `bytes.from_ints`.
- **Workaround:** `List[Int]` builder in `src/fb.xsh`; all patching done on the list, then one conversion.

## 6. `print $expr` and `??` have surprising check-time restrictions in hot paths

- **Expected:** `print $lst[1]` and `print $value ?? fallback` to display values.
- **Observed:** `print $lst[1]` fails (`argv-conversion: value of type List[Int] cannot convert to one command word`) — the `$` shorthand applies to the whole indexed expression, not the element; `print $opt ?? 0.0` fails (`display-conversion: value of type Float? cannot be displayed`). Bindings must be introduced first (`let v = lst[1]; print $v`).
- **Repro:** L0 probes `p2`/`p4`/`q8`.
- **Classification:** tooling/ergonomics, severity: low (tests bind first).
- **Workaround:** bind to a `let` before printing; no workaround needed in production code (no `print` there).

## 7. Each `bytes` pack/unpack call allocates about a kilobyte

- **Expected:** reading one integer out of `Bytes` costs about as much as `byte_at`, which allocates nothing.
- **Observed:** on `fefd5975`, Linux x86_64, per call:

  | Call | Allocated | Allocations | Instructions |
  |---|---:|---:|---:|
  | `data.byte_at(i)` | 0 | 0 | 1,136 |
  | `bytes.unpack_signed(data, 0, 8, "little")?` | 1,136 B | 13 | 15,838 |
  | `bytes.unpack_le(data, 8)?` | 624 B | 7 | 11,998 |
  | `bytes.unpack_float(data, 0, "binary64", "little")?` | 1,240 B | 16 | 17,567 |
  | `bytes.pack_signed(i, 8, "little")?` | 1,064 B | 15 | 13,502 |
  | `bytes.pack_le(i, 8)?` | 792 B | 11 | 11,397 |
  | `bytes.from_text("abcdefgh")` | 656 B | 8 | 9,458 |

  Loop included. Decoding one integer from eight `byte_at` calls costs 19,773, so the primitive barely beats them.
- **Repro:** `xarrow-unpack-allocations.xsh MODE COUNT`, allocation from `xsht runtime-stats --json`, instructions from callgrind, each minus a run with count 0.
- **Classification:** performance, medium. `from_text` shows that the cost belongs to calling a module function, not to packing. Reading a table makes one such call per number, 40% of decode instructions in the [table workload](PARITY.md#table-workload). Either a cheaper call or one call that converts a whole buffer (N integers of one width) would remove it. FB-5 asks for mutable buffers; this workload needs bulk conversion more.

## 8. A loop in a function with an inferred parameter costs nine times the annotated one

```xsh
pure annotated(values: List[Int?]) -> Int {
  var count = 0
  for v in values { if v == null { count += 1 } }
  count
}

pure inferred(values) {
  var count = 0
  for v in values { if v == null { count += 1 } }
  count
}
```

- **Expected:** the same cost. Both are called with a `List[Int?]` whose type the checker knows.
- **Observed:** on `fefd5975` the annotated loop costs 1,900 instructions and 32 bytes of allocation per item, the inferred one 17,500 and 1,960. No diagnostic mentions it.
- **Repro:** `xarrow-inferred-param-loop.xsh MODE COUNT`, measured as above.
- **Classification:** performance, medium. Sharing one helper between the four column types raised allocation from 960 MB to 2,430 MB for a 100,000-row decode. xarrow repeats the expression per type instead.

## 9. An `if` or `??` value inside `collect` costs twice the same choice written as statements

```xsh
for i in range(n) {            # 3,268 instructions per item
  var word = i
  if word >= 32768 { word -= 65536 }
  yield word
}
for i in range(n) {            # 6,302
  let word = if i < 32768 { i } else { i - 65536 }
  yield word
}
```

- **Expected:** the same cost.
- **Observed:** on `fefd5975`, Linux x86_64, callgrind, 5,000 items minus none: 3,268 against 6,302 instructions per item, and 6,135 when the value is appended to a list without `collect`. `yield data.byte_at(i) ?? 0` costs 5,327, and 2,399 when a `let` binds it first. A `??` inside a `let` has no such cost.
- **Repro:** `xarrow-if-value-in-collect.xsh MODE COUNT`.
- **Classification:** performance, medium. In the int16 decoder the statement form saved 12,000 instructions per cell. Lint suggests neither form.

## 10. `==` does not give a list literal the type of its other operand

- **Expected:** with `let names: List[Str?] = ["a", null]`, `assert names == ["a", null]` passes the check, as the annotated `let` does.
- **Observed:** "expected Str, found Null" and "expected List[Str?], found List[Str]". Binding the literal to an annotated name first works.
- **Repro:** `xarrow-list-literal-equality.xsh`.
- **Classification:** inference, low. The same gap as FB-26, which covers `Ok` and `Err`.

## 11. `?` after a call that returns no Result is accepted in `let` and refused in `yield`

- **Expected:** one answer for `bytes.from_text(text)?`, which returns `Bytes`.
- **Observed:** `let raw = bytes.from_text(text)?` passes `xsht check` and lint and hides that the call cannot fail. `yield bytes.from_text(text)?` in a `collect` typed `List[Bytes]` is "expected Result[Bytes, Error], found Bytes". A user function that returns Int behaves the same in `let`.
- **Repro:** `xarrow-result-question-in-yield.xsh`.
- **Classification:** diagnostics, low.

## 12. A subcommand named `stream` gets an error about command arguments

- **Expected:** "`stream` is reserved and cannot be used as a name", as `let stream = 1` reports.
- **Observed:** `cli main stream(input: Path) {` reports "command args cannot contain call expressions; try `$stream()`".
- **Repro:** `xarrow-command-named-stream.xsh`.
- **Classification:** diagnostics, low.

## Not deficiencies (verified working)

- `bytes.unpack_float` with `binary32`/`binary64` + `little`/`big` decodes correctly (verified against known bit patterns: 1.0 = `0x3ff0000000000000`, 1.5 = `0x3ff8000000000000`).
- `bytes.unpack_le` accepts an explicit `offset:` named argument and errors (does not read past end) when the value extends past the buffer.
- `Path.write(Bytes)` / `Path.read_bytes()` round-trip arbitrary bytes; `bytes.concat` preserves order; list `+=`, index assignment on `List`, and `match` on enum payloads all work as documented.
- `Float.floor()`/`ceil()`/`round()` return `Result[Int]` and reject non-finite values; `1.0 / 0.0` yields `Infinity`, `0.0 / 0.0` yields `NaN`, `1.0 / -0.0` yields `-Infinity` (IEEE-754 semantics relied on by the codec).
