# xgrpc — gRPC and Protocol Buffers in XSH

Native protobuf wire codec (L1 vertical slice) plus gRPC length-prefixed
message framing and HTTP/2 frame-header helpers. No HTTP/2 state machine,
no schema/descriptor parsing, no code generation, no RPC runtime yet —
see `PARITY.md` for the frozen denominator and explicit gaps.

## Layout

- `src/xgrpc/wire.xsh` — varint, tags, fixed32/64, length-delimited fields,
  zigzag, signed/unsigned reinterpretation, float packing.
- `src/xgrpc/message.xsh` — schema-driven typed encode/decode:
  all scalar kinds, nested (as opaque payloads), repeated/packed (varint
  and fixed-width), enums, unknown-field preservation, last-value scalar
  decoding and opaque nested message merging.
- `src/xgrpc/frame.xsh` — gRPC message framing (1-byte flag + 4-byte
  big-endian length) and HTTP/2 9-byte frame headers.
- `tests/` — 40 tests: golden vectors from the Go protobuf oracle,
  roundtrips, packed/unpacked equivalence, packed fixed-width goldens and
  malformed lengths, IEEE binary32/binary64 boundary and rounding regressions,
  negative cases.
- `reference.lock.json` — pins and golden-oracle provenance.
- `PARITY.md` — parity ledger. `FEEDBACK.md` — XSH deficiencies found.

## Quick start

```sh
cd projects/xgrpc
../../.tools/xsht check .        # clean
../../.tools/xsht test           # 40 passed
```

## Design notes

- **Unsigned 64-bit values are (hi, lo) pairs.** XSH `Int` is signed
  64-bit with trapping overflow and no shift operators, so varint
  accumulation and float packing are done with quotient/remainder
  arithmetic on pairs. `bytes.pack_le`/`unpack_le` are unsigned-only
  (widths 1/2/4) or signed (width 8) — the codec never relies on them
  for 64-bit values.
- **Float packing is arithmetic, not bit tricks.** `float_to_fixed64/32`
  decompose sign/exponent/mantissa via `log`, `floor`, `round`, and
  comparisons; NaN and infinities encode as canonical bit patterns.
  This is the only float→bits path XSH offers (no `pack_float`).
- **Decode accepts equivalent encodings**: field order is free,
  packed and unpacked repeated fields decode identically, non-minimal
  varints are accepted, unknown fields are preserved verbatim.
  Re-encoding normalises to the schema's field order.
- **Errors are typed**: `wire.WireError` and `message.MessageError`
  carry payloads (bad wire type, bad field number,
  wrong wire type, bad packed body, UTF-8 failures).

## Status

Initial slice implemented: wire codec + schema codec + framing helpers.
Deferred (explicitly unsupported, see PARITY.md): descriptor parsing,
`.proto` code generation, maps, oneof, presence, well-known types,
HTTP/2 transport, metadata/status/trailers, TLS, compression,
deadlines/cancellation, and any RPC client/server.
