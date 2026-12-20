# xgrpc — XSH deficiencies found

All entries are reproducers against release
`8a71ca7db861e02176a6e5151621bd10395ed588` on aarch64-apple-darwin,
found by probing `xsht api` and running minimal scripts. No upstream
issues were filed; dedupe against the fleet feedback index before
filing. Classifications: bug / missing-primitive / language-design.

## F-01 — No HTTP/2 substrate in XSH (blocker for RPC transport)

- **Expected:** an HTTP/2 client/server primitive (frame codec, HPACK,
  flow control) reachable from XSH, reusing fleet work.
- **Observed:** `net` exposes only HTTP/1.1 (`net.request`, `net.open`,
  `net.parse_request_head`); `net.listen`/`net.connect` are raw TCP.
  The fleet's `smolith/crates/laputa-h2-futures-lite` is a Rust crate
  with no `.xsh` bindings (audited 2026-12-20; smolith HEAD
  `60f80b3713eb87c95a245cc0d66624c5681aa875`). No `.xsh` file under
  `~/repos/laputa-systems` implements HTTP/2.
- **Workaround:** this lane implements only the 9-byte frame header
  and gRPC message framing; the state machine is deferred.
- **Classification:** missing-primitive (transport). RPC client/server
  remains blocked until a generic HTTP/2 substrate is exposed.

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

## F-04 — No float→bits primitive

- **Expected:** `bytes.pack_float(value, format, endian)` mirroring
  `bytes.unpack_float`.
- **Observed:** `xsht api` lists only `unpack_float`; `Float` has
  `format_number` (converts by truncation, not bit-exact) and no
  bit access. Floats must be packed by arithmetic decomposition
  (sign via `1.0/value`, exponent via `log`/`floor`, mantissa via
  scaling and `round`) — implemented in wire.xsh, verified
  round-trip including subnormals, NaN and infinities.
- **Classification:** missing-primitive. A generic float-pack would
  serve every binary format lane.

## F-05 — Reference acquisition (resolved for wire probes)

The pinned Python implementation ran against the official test message
and descriptor schemas. See PARITY.md for the exact build. This was an
environment gap, not a producer deficiency.

## F-06 — Cross-module enum patterns need a workaround

- **Expected:** `match value { wire.Varint(hi, lo) => … }` (as
  suggested by the checker's own help text).
- **Observed:** qualified constructor patterns with multiple
  bindings fail to parse (`expected ')' after constructor pattern`
  at the comma); `is wire.Varint(_, _)` fails identically. Bare
  names fail with "needs qualification". The only working forms
  are single-binding patterns or accessor functions. Worked
  around with `wire.varint_pair_of` etc. in wire.xsh (same-module
  patterns work fine).
- **Classification:** bug or language-design (parser/checker).
  This is the most surprising finding; same-module enums match
  normally.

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
