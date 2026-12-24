# xgrpc — gRPC and Protocol Buffers in XSH

Native protobuf wire codec, typed messages driven by a `protoc` descriptor
set, a bounded FileDescriptorProto metadata decoder, gRPC length-prefixed message framing
and HTTP/2 frame-header helpers. No HTTP/2 state machine, no `.proto`
parsing, no code generation and no RPC runtime. This is not a gRPC
implementation — see
`PARITY.md` for the frozen denominator and explicit gaps.

## Layout

- `src/xgrpc/wire.xsh` — varint, tags, fixed32/64, length-delimited fields,
  zigzag, signed/unsigned reinterpretation, float packing.
- `src/xgrpc/message.xsh` — schema-driven typed encode/decode:
  all scalar kinds, nested (as opaque payloads), repeated/packed (varint
  and fixed-width), enums, unknown-field preservation, last-value scalar
  decoding and opaque nested message merging.
- `src/xgrpc/schema.xsh` — loads a FileDescriptorSet: messages, fields, maps,
  oneofs, enums, and service and method metadata, with type names resolved.
- `src/xgrpc/typed.xsh` — decodes, merges, builds and encodes typed messages
  of a loaded set.
- `src/xgrpc/protojson.xsh` — writes and reads typed messages as JSON, with the
  forms of the well-known types.
- `src/xgrpc/jsontext.xsh` — strict JSON text as a tree that keeps numbers as
  they were written.
- `src/xgrpc/show.xsh` — compact text of a typed message.
- `src/xgrpc/descriptor.xsh` — bounded FileDescriptorProto decoder using
  the message codec: file name/package/syntax, top-level message names and
  their field definitions (name, number, label, type, type_name). Nested
  messages/enums, dependencies, services, extensions, options, `json_name`,
  oneof, source info and Editions are rejected explicitly.
- `src/xgrpc/frame.xsh` — gRPC message framing (1-byte flag + 4-byte
  big-endian length) and HTTP/2 9-byte frame headers.
- `tests/` — 87 tests: typed messages and their JSON against Go goldens, golden vectors from the Go protobuf oracle,
  descriptorpb FileDescriptorProto goldens, roundtrips, packed/unpacked
  equivalence, packed fixed-width goldens and malformed lengths, IEEE
  binary32/binary64 boundary and rounding regressions, negative cases, and
  `tests/http2_exposure.xsh` (HTTP/1.1 head parser rejects the HTTP/2
  client preface and a binary SETTINGS frame header; see FEEDBACK.md F-01).
- `fixtures/conformance.xsh` — testee for upstream's conformance protocol,
  with Protobuf or JSON as input and output. PARITY.md has the results and says which runner was used.
- `reference.lock.json` — pins and golden-oracle provenance.
- `PARITY.md` — parity ledger. `FEEDBACK.md` — XSH deficiencies found.

## Quick start

```sh
bin=$(dev/acquire)
export PATH="$bin:$PATH" XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off
cd projects/xgrpc
xsht check .
xsht test
```

## Typed messages

```sh
protoc --include_imports --descriptor_set_out=shapes.binpb shapes.proto
```

```xsh
use xgrpc.message
use xgrpc.schema
use xgrpc.typed

let pool = schema.load(p"shapes.binpb".read_bytes()?)?
var point = typed.empty(pool, "xgrpc.lane2.Point")?
point = typed.with_field(pool, point, "x", .Scalar(.Number(3)))?
point = typed.with_field(pool, point, "y", .Scalar(.Number(-4)))?
let data = typed.encode(pool, point)?
let again = typed.decode(pool, "xgrpc.lane2.Point", data)?
```

`protojson.encode(pool, point)?` gives `{"x":3,"y":-4}`, and
`protojson.decode(pool, "xgrpc.lane2.Point", text)?` reads it back.

`protoc` is a development tool here. At run time only the descriptor set is
needed. `decode`, `merge` and `encode` take limits, by default 4 MiB and 100
nested levels.

## Design notes

- **Unsigned 64-bit values are (hi, lo) pairs.** XSH `Int` is signed
  64-bit with checked overflow. Each half holds one unsigned 32-bit word.
- **Floating-point fields** use `bytes.pack_float` with little-endian
  binary32 or binary64. The message encoder emits the packed field
  directly. The fixed-word helpers remain available for bit inspection.
- **Decode accepts equivalent encodings**: field order is free,
  packed and unpacked repeated fields decode identically, non-minimal
  varints are accepted, unknown fields are preserved verbatim.
  Re-encoding normalises to the schema's field order.
- **Errors are typed**: `wire.WireError`, `message.MessageError` and
  `descriptor.DescriptorError` carry payloads (bad wire type, bad field
  number, wrong wire type, bad packed body, UTF-8 failures, unsupported
  descriptor fields, missing/invalid field definitions).

## Status

Implemented: wire codec, flat schema codec, typed messages for proto2,
proto3 and edition 2023 descriptor sets, MessageSet on the wire, their JSON form, a conformance testee, FileDescriptorProto metadata decoder and framing
helpers.
Not supported (see PARITY.md): editions other than 2023, extension values as typed fields,
default values, the text format, `.proto` parsing and code
generation, HTTP/2 transport (current XSH exposure audit in FEEDBACK.md F-01),
metadata/status/trailers, TLS, compression, deadlines/cancellation, and any
RPC client/server.
