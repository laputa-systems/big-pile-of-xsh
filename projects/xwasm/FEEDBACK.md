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
eight-byte cells in lists (F14); the decoder reads bytes via
`byte_at` + `?? -1`.

## F5 — No `f32` type and no bits of a `Float` in one call — feature

No `f32` type, no `Float` remainder (`7.5 % 2.0` → type mismatch),
and originally no float packing. With `bytes.pack_float` and
`bytes.unpack_float` every f32 and f64 instruction now runs exactly:
`Float` arithmetic is IEEE double arithmetic, infinities and NaN included, and
packing as `binary32` rounds once more to nearest even, which is exact for one
operation. Comparisons, signs, rounding and conversions to integers work on the
bits, because `floor`, `ceil` and `round` return an `Int` and lose a negative zero.

What is missing is the cost. An `Int` becomes a `Float` only through a buffer:

```xsh
pure number(bits: Int) -> Float {
  bytes.unpack_float(bytes.pack_signed(bits, 8, "little") ?? b"", 0, "binary64", "little") ?? 0.0
}
```

On `6a1d52c9` one call takes about 18,000 callgrind instructions, and the way back as
many, against about 2,000 for `x + 1.5` in place. An `f64.add` therefore spends about
100,000 instructions in `src/float.xsh`. A pair of methods, bits to `Float` and back, for
`binary64` and `binary32`, would remove most of that.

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

## F11 — record literal with an empty list inside a constructor argument — bug

Release `fefd5975`, Linux x86_64. `xsht check` stops with
`compact.indexed-build`: "ground match expression has no subject contract …
ExprListComp". There is no match in the program. Expected: accepted, prints 1.

```xsh
type Item = {tags: List[Int], n: Int}
type Box = {items: List[Item]}
pure make(ns: List[Int]) -> Box { Box(items: [{tags: [], n: n} for n in ns]) }
print make([1]).items.len()
```

`tags: [0]`, `Item(tags: [], n: n)` and `{items: …}` in place of `Box(items: …)`
each pass. The test helper `with_body` uses `decode.FuncBody(…)` for this reason.

## F12 — an in-place store after passing the collection to a function walks all of it — performance

Release `fefd5975`. `m[k][i] = v` on a local map of lists takes constant time.
So does passing the map to a pure function. When a loop does both, each store
takes time proportional to the whole collection, with no extra allocation.
Execution CPU per iteration, 1,000 iterations, one process each:

| Entries × cells | Store only | Call only | Call, then store |
|---|---:|---:|---:|
| 10 × 64 | | | 14 µs |
| 100 × 64 | | | 62 µs |
| 1,000 × 64 | 1.0 µs | 2.0 µs | 724 µs |

A `List[List[Int]]` of 1,000 × 64 takes 1,068 µs. In the interpreter a helper
that read memory made the 800-word sparse workload take 2.2 s instead of
0.5 s. Loads are now written out inside the loop. Expected: after the call has
returned and dropped its argument, the store is as cheap as without the call.

On `6a1d52c9` the walk is cheaper but still there. Callgrind instructions per
iteration of the program below, 1,000 iterations minus none: 18,800 with 10 entries,
50,600 with 100 and 365,800 with 1,000, about 350 for each entry.

```xsh
pure peek(m: Map[Int, List[Int]]) -> Int { m[0][0] }
pure work(entries: Int, count: Int) -> Int {
  let row = [0 for _ in range(64)]
  var m: Map[Int, List[Int]] = {[i]: row for i in range(entries)}
  var total = 0
  for i in range(count) {
    total += peek(m)
    m[0][1] = i
  }
  total
}
```

## F13 — `match` on an enum tests arms in order — performance

Release `fefd5975`, callgrind instructions per call of a function that matches
one `Int` payload, 500 calls minus none:

| Arms | Arm taken | Instructions |
|---:|---:|---:|
| 4 | 1 | 22,038 |
| 4 | 4 | 26,377 |
| 160 | 1 | 30,877 |
| 160 | 80 | 144,958 |
| 160 | 160 | 258,558 |

Each arm passed over costs about 1,430 instructions. An instruction set is the
natural use of a large enum, and `execute` has 141 arms. Expected: when all
arms are plain variants of one enum, dispatch cost does not depend on position.

## F14 — what a mutable byte buffer would have to beat (FB-5) — feature

`fixtures/memory_cells.xsh` measures one eight-byte access without the
interpreter around it. Callgrind instructions per access on `fefd5975`, with
the empty loop (4,098) subtracted:

| Access | Instructions |
|---|---:|
| one `word_xor` call, the floor for one method call | 3,631 |
| store, aligned | 22,702 |
| store, three bytes off alignment | 45,490 |
| load, aligned | 15,515 |
| load, three bytes off alignment | 28,889 |
| aligned load from immutable `Bytes`, `slice` and `unpack_le` | 15,916 |

These figures include a few string comparisons that select the mode. A buffer
helps this lane only if it provides all of the following:

- A bounds-checked little-endian load and store of 1, 2, 4 and 8 bytes at any
  byte offset, each as one call of about 4,000 instructions. That would be 4 to
  11 times cheaper than the table. A byte-only setter would need eight calls
  for one word, about 29,000 instructions, and lose to the cells.
- In-place mutation through a mutable local that stays constant-time after the
  buffer has been passed to a function (F12), with value semantics for copies.
- One byte per byte. Cells take 2.2 KB per 512 bytes, about 4.3 times.
- Zero-filled creation without touching every byte, or sparse storage. 1,024
  pages cost nothing here until written; a flat buffer would take 64 MB.

The gain for the whole interpreter is limited. An `i64.store` costs about
123,000 instructions there, of which about 23,000 are the memory update, so an
ideal buffer saves at most about a fifth. F13 is the larger cost.

## F15 — a record field cannot default to an enum variant — feature

Release `6a1d52c9`. `xsht check` reports `check.record-default`: "record default must
be a literal or a previously declared immutable literal constant". A plain variant is
as constant as a number. Expected: accepted.

```xsh
enum Mode { Active, Passive }
type Segment = {size: Int, mode: Mode = .Active}
print Segment(size: 1).size
```

A new field in `decode.Element` and `decode.Data` is therefore required, and every
constructor call had to name it.

## Not deficiencies

- Enum variants need commas; `test` declarations use `test NAME { |ctx| … }`
  with `else =>` catch-alls and block arms. These are documented
  language conventions, not bugs.
