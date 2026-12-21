# xwasm — XSH deficiencies found (L0/L1/L3)

Toolchain: `release-8a71ca7db861e02176a6e5151621bd10395ed588`
(aarch64-apple-darwin), `.tools/xsh` / `.tools/xsht` only. All repros
below are minimal XSH snippets checked with `xsht check` / `xsht test`
on 2026-12-20. Classification: bug / perf / feature / tooling.
No upstream issue was filed from this lane; entries are deduplicated
against the probes run in this session only.

## F1 — No integer shift or bitwise operators for `Int` — feature

Expected: `1 << 1 == 2`, `5 & 3 == 1`, `5 | 3 == 7` for `Int`.
Observed:

- `1 << 1` → `parse.expected-expression`.
- `5 & 3` / `5 | 3` → `check.set-operator`: "`&` requires two sets, not Int".
- `Int.bit_and/bit_or/clear_bits` exist but **require non-negative
  operands** (`runtime.error`: "bitset methods require non-negative
  Int operands"), so `(-1).bit_and(255)` traps at runtime even though
  the check passes. The interpreter therefore implements shifts and
  bitwise ops by repeated halving/doubling and bit extraction.

Minimal repro:

```xsh
test t { |ctx|
  assert 1 << 1 == 2
}
```

## F2 — Checked integer arithmetic traps on overflow — by design, documented

`9223372036854775807 + 1` traps `integer-overflow` at runtime (it does
not wrap). This is a deliberate XSH safety property, not a bug, but it
forces every Wasm wrapping operation to be explicit: the interpreter
wraps i32 results explicitly. Signed halves keep the partial products
of i64 multiply representable. The interpreter carries into the high half
and discards bits above bit 63 when recombining the result. Also, integer literals outside
the signed 64-bit range are rejected at check time, including
`-9223372036854775808` written as a literal (write it as
`-9223372036854775807 - 1`).

## F3 — `Int` has no unsigned 64-bit representation — feature

`let u: UInt = 18446744073709551615` → `check.int-literal`: "integer
literal is outside the 64-bit signed range". Unsigned 64-bit values are
therefore stored as signed bit patterns and compared via sign-bit
case analysis (`ugt`). For high-bit dividends and positive divisors above
one, `divide_unsigned` divides the upper 63 bits, then incorporates the
low bit without forming an overflowing double remainder. This preserves
all patterns on the wire while keeping XSH arithmetic checked.

## F4 — `Bytes` has no index or mutation access — feature

`b[0]` → `check.index-type`: "indexing requires List or Record";
`b[0] = 9` → `check.assign-target`. Byte access is only
`Bytes.byte_at(i) -> Int?`, `Bytes.slice`, and whole-buffer
`bytes.from_ints` / `bytes.pack_le` / `bytes.unpack_le` /
`bytes.unpack_float`. The current release adds `bytes.pack_float` but still has no way to
write a single byte in place. The interpreter keeps memory as
`List[Int]` and rebuilds it on store; the decoder reads bytes via
`byte_at` + `?? -1`.

## F5 — No `f32` type; float arithmetic is host-`Float` only — feature

No `f32` type, no `Float` remainder (`7.5 % 2.0` → type mismatch),
and originally no float packing. The encoder now preserves raw constant
bits with unsigned 32-bit and signed 64-bit packing, but f32/f64 arithmetic,
truncation and conversion opcodes cannot be executed faithfully, so
the interpreter traps `Unsupported(opcode)` for them. This is the
main L3 gap.

## F6 — `match` on `Int?` / enum payloads does not narrow — tooling

`match data.byte_at(pos) { Ok(v) => … }` fails because `byte_at`
returns `Int?`, not `Result`; binding `v =>` keeps type `Int?`.
Workaround used throughout: `if data.byte_at(pos) == null { … } else
{ data.byte_at(pos) ?? -1 }`. Related: multi-field constructor
patterns inside `Err(...)` (`Err(validate.BodyCount(a, b))`) fail
with "expected `)` after constructor pattern" — nested constructor
patterns in Result arms are limited; bind the payload and match again.

## F7 — Result arm loses the index type during lowering

Save this standalone reduction as `lookup.xsh`. On the locked Darwin
arm64 pair, `xsht check lookup.xsh` exits 2 with
`compact.indexed-build` during `full_ir_verification`. The diagnostic
says “ground UInt index key has no checked type” even though the payload
is declared Int.

```xsh
enum Instr { Call(Int), Nop }
enum Problem { Invalid }
pure lookup(ins: Instr, items: List[Int]) -> Result[Int, Problem] {
  match ins {
    Call(idx) => Ok(items[idx]),
    Nop => Err(Invalid)
  }
}
```

The expected result is successful lowering. Replacing the Call arm with
the following block passes on the same pin.

```xsh
Call(idx) => {
  let key = idx
  Ok(items[key])
},
```

A plain Int return with `Call(idx) => items[idx]` and `Nop => 0` passes too.
The failing case needs neither imports nor nested indexing. In the real
validator at 3f9e804, remove `let call_idx = idx` in the decode.Call arm
and use `m.types[m.func_types[idx]]` directly. Run
`xsht check src/validate.xsh` from the lane. [XSH #930](https://github.com/laputa-systems/xsh/pull/930) fixed the verifier. Both cases lower with `release-7c95adff24bae1f83d050945f2c0d57d4fd6b5cb`. The validator and interpreter now use the index directly.

## F8 — `else` must be on the same line as the closing `}` — tooling

`if x { … }\nelse { … }` → `parse.detached-else`. Chained
`if/else if` must be written on one line. The decoder and interpreter
use long single-line chains for this reason. (Documented behavior,
recorded for ergonomics.)

## F9 — `??` in function signatures is ambiguous with `?` — tooling

`leb.encode_u(i)??` (intended as propagation) is parsed as
null-coalesce and fails. Use a single `?` and an error-translating
wrapper (`encode.xsh::leb_u`).

## F10 — `bytes.from_ints` validates but `pack_le` has no signedness flag — feature

`bytes.pack_le(value, width)` and `bytes.unpack_le(data, width)` take
no signedness parameter; the contract says "the selected signedness
is explicit" but the signature shown by `xsht api` does not expose
one. The lane avoids these for signed i32 values and uses explicit
LEB128 / manual byte assembly instead.

## Not deficiencies

- Enum variants need commas; `test` declarations use `test NAME { |ctx| … }`
  with `else =>` catch-alls and block arms. These are documented
  language conventions, not bugs.
