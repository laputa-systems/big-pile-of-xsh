# xgrpc — gRPC and Protocol Buffers in XSH

Native protobuf wire codec, typed messages driven by a `protoc` descriptor
set, a bounded FileDescriptorProto metadata decoder, and gRPC calls over XSH's
own HTTP/2 connections, as client and as server. There is no `.proto` parsing
and no code generation. `PARITY.md` has the frozen denominator and the gaps.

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
- `src/xgrpc/rpc.xsh` — metadata, status, deadlines and the messages of a
  call, for both sides, and `call`, which runs one client call to its end.
- `tests/` — 95 tests: calls between two XSH processes, typed messages and their JSON against Go goldens, golden vectors from the Go protobuf oracle,
  descriptorpb FileDescriptorProto goldens, roundtrips, packed/unpacked
  equivalence, packed fixed-width goldens and malformed lengths, IEEE
  binary32/binary64 boundary and rounding regressions, negative cases, and
  `tests/http2_exposure.xsh` (the HTTP/1.1 head parser rejects HTTP/2 input).
- `fixtures/rpc_client.xsh`, `fixtures/rpc_server.xsh` — a client and a server
  with a unary call, a stream each way and many two-way calls at once. The
  comparison runs them against gRPC for Go in all four pairings.
- `examples/invoke.xsh` — calls any method of a descriptor set with JSON messages from
  standard input and prints the answers as JSON.
- `examples/shapes_server.xsh` — a small typed service with all four kinds of call.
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

## Calls

```xsh
use net
use xgrpc.rpc

let connection = net.connect("127.0.0.1", 50051, timeout: 5s)?
let http2 = connection.http2_client()?
let reply = rpc.call(http2, "127.0.0.1:50051", "/shapes.Shapes/Move", [data], timeout_ms: 2000)?
let answer = reply.messages[0]
```

For TLS, call `tls_connect` with `alpn: ["h2"]` before `http2_client`. A
status other than OK is `RpcError.Refused` with its code, message and trailers.
From the command line, with one JSON message on each line:

```sh
xsh examples/shapes_server.xsh fixtures/typed/lane.binpb   # prints its port
echo '{"implicitText":"tri","implicitInt":3,"point":{"x":-1,"y":2}}' |
    xsh examples/invoke.xsh fixtures/typed/lane.binpb PORT /xgrpc.lane3.Shapes/Get
```

`call` takes one call at a time. A program with several, and every server,
takes the events of `next_event` itself and uses the pure half of the module, as
`fixtures/rpc_server.xsh` does.

A server knows that its last answers left when `next_event` returns `Closed` with
code 0 after `finish`. If the connection ended with anything unsent, the same call
fails instead. That a client received an answer only the client can say.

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
proto3 and edition 2023 descriptor sets, MessageSet on the wire, their JSON form, a conformance testee, a FileDescriptorProto metadata decoder, and unary and
streaming calls over HTTP/2 with metadata, status, deadlines and cancellation.
Not supported (see PARITY.md): editions other than 2023, extension values as typed fields,
default values, the text format, `.proto` parsing and code
generation, compressed messages, and what gRPC libraries add on top of a call:
name resolution, load balancing, retries, health checks and reflection.
