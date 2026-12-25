# xgrpc — XSH deficiencies found

All entries are reproducers against release
`8a71ca7db861e02176a6e5151621bd10395ed588` on aarch64-apple-darwin,
found by probing `xsht api` and running minimal scripts. No upstream
issues were filed; dedupe against the fleet feedback index before
filing. Classifications: bug / missing-primitive / language-design.

## F-01 — No public HTTP/2 transport for gRPC (resolved by XSH #1375)

XSH had HTTP/2 only inside `net.start` and its siblings: no streams, no trailers,
no server and no cleartext client, so no call was possible.

[XSH #1375](https://github.com/laputa-systems/xsh/pull/1375) adds
`TcpConnection.http2_client` and `http2_server`. Both give an `Http2Connection`
on Smolith's engine, with streams known by number and one `next_event` for all of
them. `src/xgrpc/rpc.xsh` needs nothing else: it has no HTTP/2 state, HPACK or
flow-control code.

One gap showed in use. The engine could not say whether queued data had left, so
a server could have ended with `Closed` code 0 although a peer that lowered its
window never got the end of an answer. This was reproduced: 262,144 bytes missing
and no error. XSH #1375 now checks its own outgoing frames, and
[Smolith #94](https://github.com/laputa-systems/smolith/pull/94) adds the question
to the engine. Nothing in this lane works around it.

## F-02 — No shift operators; `Int` is signed 64-bit with trapping overflow

- **Expected:** `<<` / `>>` or bit-manipulation on arbitrary-width
  integers for binary codecs.
- **Observed:** the grammar has no shift operator; `Int` arithmetic
  traps on overflow (`9223372036854775807 + 1` → `integer-overflow`).
  `Int.bit_and`/`bit_or`/`clear_bits` exist but only for non-negative
  operands. Integer literals are limited to signed 64-bit.
- **Impact:** 64-bit varints and float bit patterns must be handled
  as (hi, lo) pairs with quotient/remainder arithmetic — done here,
  but every binary codec pays the same tax.
- **Classification:** missing-primitive (bit ops). A generic
  fixed-width unsigned type (or shift ops) would benefit xarrow,
  xwasm, and xgrpc alike.

## F-03 — `bytes.pack_le` / `unpack_le` signedness is width-dependent

- **Expected:** a signedness-explicit fixed-width pack/unpack.
- **Observed:** `pack_le` accepts only unsigned values in [0, 2^width−1]
  (negatives error); `unpack_le` returns unsigned for widths 1/2/4
  but signed for width 8 (`0x8000…00` → −9223372036854775808).
  `pack_be`/`unpack_be` behave the same way. Widths other than
  1/2/4/8 error.
- **Impact:** width-3 HTTP/2 length fields and signed fixed64 need
  manual byte assembly. Documented in frame.xsh (manual 3-byte
  length) and wire.xsh (pair-based fixed64).
- **Classification:** language-design / API wart (silent width-8
  sign flip is a trap).

## F-04 — Float packing (resolved in 867789772)

- **Expected:** `bytes.pack_float(value, format, endian)` mirroring
  `bytes.unpack_float`.
- **Observed:** `xsht api` lists only `unpack_float`; `Float` has
  `format_number` (converts by truncation, not bit-exact) and no
  bit access on the original release.
- **Resolution** — [XSH #932](https://github.com/laputa-systems/xsh/pull/932)
  replaces the arithmetic conversion. Compare tagged bytes with
  `dev/check oracle-xgrpc` and the packed Go boundary vectors.

## F-05 — Reference acquisition (resolved for wire probes)

The pinned Python implementation ran against the official test message
and descriptor schemas. See PARITY.md for the exact build. This was an
environment gap, not a producer deficiency.

## F-06 — Explicit module names in constructor patterns

On the baseline pair, matching `wire.Varint(hi, lo)` fails at the
comma. The original report overlooked `.Varint(hi, lo)`. This inferred
form works for the imported enum on the same release and is preferred
by lint. The message decoder uses it directly. The four optional
wire accessors are removed. [XSH #931](https://github.com/laputa-systems/xsh/pull/931)
adds the explicit syntax tested by the [FB-11 probe](../../docs/feedback-index.md#release-comparison-on-linux-arm64-musl).

## F-07 — Enum/error constructors collide with builtin names

- **Expected:** `enum Value { Int(Int), Bool(Bool), … }` to work.
- **Observed:** constructors named `Int`, `Str`, `Bytes`, `Bool`,
  `Float` are rejected as "conflicts with a built-in type", and
  `error CodecError` is rejected as a builtin error family. The
  codec uses renamed variants (`Number`, `Real`, `Flag`, `WireError`)
  throughout. Also: `##` doc comments are only allowed directly
  above `export` declarations — private helpers with `##` are
  "orphan" errors.
- **Classification:** language-design (naming restriction is
  documented behaviour, but the error family collision is
  surprising).

## F-08 — Inference for a Result error conversion

XSH infers generic callables. `pure identity(value) { value }` works with
both Int and Str in the same script. Explicit callable type parameters
are the wrong probe. Save this as lift.xsh and run `xsht check lift.xsh`
on the lane pin.

```xsh
error WireError = Truncated
error MessageError = Wire(error: WireError)
pure lift_result(result) {
  match result {
    Ok(v) => Ok(v),
    Err(e) => Err(MessageError.Wire(error: e))
  }
}
let a: Result[Int, WireError] = Ok(42)
let b: Result[Str, WireError] = Ok("yes")
let x: Result[Int, Error] = lift_result(a)
let y: Result[Str, Error] = lift_result(b)
```

The checker reports `check.local-inference` with `Build(RecoveryType)`,
and specializes the input to Int. [XSH #930](https://github.com/laputa-systems/xsh/pull/930)
restores both calls by completing the error-only branch with the sibling
success type. The original probe also requested MessageError on the
output. That narrower expectation was incorrect. An unconstrained
`Ok(v)` has the general Error family under XSH's contextual Result rules.
The lane can already retain MessageError with a single generic helper
on the original pin. Return the error early and leave the success arm
as the payload. This removes six specialized functions independently
of the producer fix. Keep the two explicit constructors in the FB-13
regression probe to distinguish the two cases.

## F-09 — Lint asks for a variant form that the grammar rejects at a line start

`lint.prefer-inferred-variant` warns on `shapes.Real(half)` as the last line of a
function, gives no help text, and exits 1. `--fix` leaves the warning. Without the
qualifier the line begins with `.Real`, which continues the line above, so
`xsht check` reports `unknown method Real on Float`. The form that satisfies both
is `(.Real(half))`, which `lint.redundant-tail-return` already suggests.

```xsh
use shapes

pure halve(n: Int) -> shapes.Value {
  let half = n.float() / 2.0
  shapes.Real(half)
}
```

`shapes.xsh` holds `export enum Value { Real(Float), Whole(Int) }`. Seen on
`fefd5975`, Linux x86_64.

- **Expected:** the warning names the parenthesized form and `--fix` writes it.
- **Classification:** diagnostics, low.

## F-10 — Reading a map entry with `get` makes the next append copy the list

`m[key] += [x]` takes constant time. After `m.get(key)` in the same iteration it
copies the whole list, even when the result is dropped at once. This made
`typed.decode` quadratic: 25 s for 48 KB.

```xsh
pure filled(n: Int) -> Int {
  var lists: Map[Int, List[Int]] = {}
  for i in range(n) {
    if lists.get(1) is Err(_) { lists[1] = [] }
    lists[1] += [i]
  }

  lists[1].len()
}
```

| Items | With `get` | With `1 not in lists` |
|---:|---:|---:|
| 1,000 | 52.6 M | 14.6 M |
| 2,000 | 166.0 M | 21.0 M |
| 4,000 | 599.8 M | 33.8 M |
| 8,000 | 2,295.5 M | 59.3 M |

Instructions counted by callgrind on `fefd5975`, Linux x86_64. FB-30 is a
walk without allocation after a call. This one allocates: 64 MB at 2,000 items.
`lists[1] = lists[1].push(i)` is slow as well.

- **Expected:** a dropped lookup result does not keep the list shared.
- **Classification:** performance, high.

## F-11 — The bits of a NaN cannot be kept

`bytes.unpack_float` reads any NaN and `bytes.pack_float` documents one canonical
NaN. No other call gives a `Float`'s bits, so a decoder that offers `Float` values
cannot write back what it read. Go keeps the bits, Python does not.

- **Expected:** a bits accessor, or a packing mode that keeps the NaN.
- **Classification:** missing primitive, low.

## F-12 — `fail .Variant` as a bare match arm reports an unresolved name

- **Repro:** `else => fail .Bad(n:),` as the last arm of `let x = match n { ... }`.
- **Expected:** the diagnostic of FB-36, or better, the advice to add braces.
- **Observed on `fefd5975`:** ``check.unresolved-name: unresolved name `fail` ``,
  because the arm is read as the field `.Bad` of a name `fail`. With braces it
  passes. This is another form of FB-36, not a new defect.
- **Classification:** diagnostics, low.

## F-13 — `return if` refuses branches that are calls returning a Result

```xsh
type Step = {next: Int}

pure one(n: Int) -> Result[Step] { Ok(Step(next: n)) }

pure pick(n: Int) -> Result[Step] {
  return if n == 1 { one(n) } else { one(n + 1) }
}
```

`xsht check` says `expected Record, found Result[Record, Error]` for both calls. The
same `if` passes without `return`, and so does `return if` with `Ok(...)` and
`Err(...)` in its branches. `return match` behaves like `return if`. Seen on
`547ec45a` and `6a1d52c9`, Linux x86_64. The lane uses two `return ... when` lines.

- **Expected:** a branch may be any expression that `return` takes alone.
- **Classification:** bug, medium.

## F-14 — JSON numbers above 63 bits cannot be read, and no call keeps their text

`json.decode("18446744073709551615")` fails with `CodecError.Overflow`, as documented.
JavaScript, Go and Protobuf peers write such numbers, and upstream's conformance suite
requires `{"optionalUint64": 18446744073709549568}` to be read. A `Float` in its place
would lose digits. `src/xgrpc/jsontext.xsh` is a reader of 180 lines for this reason alone:
it keeps each number as text. It takes about 2 us for each byte that it looks at.

- **Expected:** an option of `json.decode` that gives numbers as text, like Go's
  `UseNumber` and Python's `parse_int`.
- **Classification:** missing primitive, medium.

## F-15 — A regular expression cannot be matched at an offset, and `Regex.find` keeps every match

A tokenizer needs the match that starts at a given byte. `Regex.find` gives all
matches of the text at once, at about 800 bytes each, and slicing the rest of the text for
every token takes quadratic time.

```xsh
proc main(n: Str) [error, io] {
  let text = "0,".repeat(n as Int)?
  print f"{rx"[0-9]+|,".find(text).len()}"
}
```

| Text | Matches | Peak memory |
|---:|---:|---:|
| 2 KB | 2,000 | 23 MB |
| 200 KB | 200,000 | 189 MB |
| 1 MB | 1,000,000 | 856 MB |

Seen on `6a1d52c9`, Linux x86_64.

- **Expected:** `Regex.match_at(text, offset)`, or a stream of matches.
- **Classification:** missing primitive, medium.

## F-16 — `fail` takes a constructor but not an error value

`fail .Wrong(name:)` works. With `pure wrong(name: Str) -> Bad`, `fail wrong("n")` is
refused with `expected Str, found Bad`, although `Err(wrong("n"))` is accepted in the same
place. A function that builds one error for many callers therefore needs
`return Err(...) when` instead of `fail ... when`, or a constructor around it.

- **Expected:** `fail` takes a value of the function's error type.
- **Classification:** language design, low.

## F-17 — Two parsers do more or less than their contracts say

- `Str.parse_float` promises an error for "malformed or non-finite input".
  `"1e400".parse_float()` gives `Infinity` and `"nan".parse_float()` gives `NaN`.
- `Str.base64_decode` promises an error for an "invalid alphabet or padding". It
  accepts `A Q==` and `AQ`. It refuses `AR==`, where only spare bits differ from `AQ==`,
  and has no form for the URL alphabet. JSON for Protobuf needs all four decided the other
  way, so the lane checks the text first and pads it with `A`.

Seen on `6a1d52c9`, Linux x86_64.

- **Expected:** the contracts say what happens, and base64 has a strict and a URL form.
- **Classification:** documentation and missing primitive, low.

## F-18 — A short record field loses its narrowing under an optional result

`xsht check` passes and running fails with `compact.indexed-build`, "ground
producer value disagrees with its checked contract", when a record literal is the
value of an optional record type and a field written as `payload` names a
variable that a null check narrowed. `payload: payload`, a constructor, or a
result type that is not optional all run. Met while writing a frame reader.

```xsh
type Frame = {kind: Int, payload: Bytes}
pure pick(payload: Bytes?) -> Frame? {
  if payload == null { return null }
  {kind: 1, payload}
}
print (pick(b"x") == null)
```

The checker knows the narrowed type. The short field has no row that carries it
to the verifier, which then sees `Bytes?`, and only looks into the fields of a
literal when the expected type is a plain record.

## F-19 — No compression of bytes in memory

A gRPC message may be compressed on its own. The calls that XSH has work on files:

- `archive.decompress_bytes(source, max_bytes:)` gives `Bytes` with a limit, but reads a file, and
  not raw DEFLATE or zlib.
- `compression.transform` knows `gzip`, `zlib` and `deflate-raw`, but goes from file to file and has no
  limit. The 291,170 bytes of gzip below became a file of 300,000,000.

```xsh
# head -c 300000000 /dev/zero | gzip > zeros.gz
compression.transform(source: p"zeros.gz", destination: p"zeros", format: "gzip", decode: true)?
print f"{p"zeros".metadata()?.size}"
```

A server would have to write every message to disk and read it back. So xgrpc refuses compressed
messages, and xcrdt cannot read Automerge's saved documents, whose columns are raw DEFLATE.

- **Expected:** compression and decompression from `Bytes` to `Bytes` for gzip, zlib and raw
  DEFLATE, with a required or default limit on the result.
- **Classification:** missing primitive, medium. Seen on `93f6b993`, Linux x86_64.
