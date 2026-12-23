# xgrpc — Parity Ledger

Frozen denominator for L1 (2026-12-20). Pins: see `reference.lock.json`.
Normative: protobuf encoding guide; gRPC PROTOCOL-HTTP2.md; RFC 9113 §4.1.
Status values: `done` (tested), `unsupported` (explicit diagnostic),
`deferred` (not attempted this slice), `blocker` (needs upstream).

## L1 — protobuf wire codec (denominator)

| Feature | Status | Evidence |
|---|---|---|
| Varint encode/decode, minimal + non-minimal acceptance | done | tests/wire.xsh: varint_150, varint_max_and_min_roundtrip, varint_rejects_overlong_and_truncated. Goldens: Go protowire. |
| Tag encode/decode (field ≤ 2^29−1, wire 0/1/2/5) | done | tests/wire.xsh: field_tag_varint_150, field_rejects_bad_wire_and_field_number |
| fixed32 / fixed64 (unsigned bit patterns) | done | tests/wire.xsh: fixed32_and_fixed64_match_go_goldens; tests/message.xsh: packed_fixed_width_goldens_match_go_oracle |
| Length-delimited (string/bytes/message payloads) | done | tests/wire.xsh: string_and_bytes_match_go_goldens |
| int32/int64 (sign-extended 10-byte varints) | done | tests/wire.xsh: negative_int32_is_ten_byte_varint, int64_bit_patterns, int64_negative_high_word (Go wrapperspb.Int64) |
| uint32/uint64, sint32/sint64 (zigzag) | done | tests/wire.xsh: zigzag_roundtrips |
| float (binary32) / double (binary64), incl. NaN/±inf/−0.0/subnormals | done | tests/wire.xsh: float_roundtrips, float64_finite_extremes_match_go_oracle, float32_boundaries_and_rounding_match_go_oracle, float_special_bit_patterns; tests/message.xsh: packed_float_boundary_goldens_match_go_oracle |
| enum (int32 semantics) | done | tests/message.xsh: encode_decode_roundtrip_all_kinds |
| Nested messages | done (opaque payload) | encode stores payload Bytes; decode returns Message(Bytes). Typed nested decode needs a sub-schema — deferred. |
| Repeated varints, packed + unpacked | partial | tests/message.xsh: mixed packed and unpacked forms, including descriptors preferring unpacked; Go v1.36.12 oracle |
| Repeated fixed-width packed fields | done | tests/message.xsh: packed_fixed_width_goldens_match_go_oracle, packed_fixed_decode_ignores_encoding_preference, packed_fixed_rejects_malformed_lengths; Go v1.36.12 oracle |
| Unknown fields | done (preserved in `Decoded.unknown`) | tests/message.xsh: unknown_fields_are_preserved_not_dropped |
| Field order freedom | done | tests/message.xsh: field_order_is_not_significant |
| Duplicate singular field | last scalar wins, opaque nested payloads concatenate | tests/message.xsh `duplicate_singular_last_wins`, `duplicate_nested_merges_payloads` |
| Wrong wire type / bad UTF-8 / bad packed body | done (typed errors) | tests/message.xsh: wrong_wire_type_is_rejected, invalid_utf8_string_is_rejected |
| Deterministic encoding | done | encode walks entries in given order; re-encode of decoded message is byte-identical (test) |
| Descriptor parsing (FileDescriptorProto metadata subset) | done (bounded) | `src/xgrpc/descriptor.xsh` decodes file syntax/name/package, top-level message names and field definitions (name, number, label, type, type_name) through the message codec; tests/descriptor.xsh matches Go descriptorpb v1.36.12 goldens pinned by dev/oracle/descriptor_golden_test.go. Missing/empty names, missing definition keys, invalid field numbers, unknown labels/types, malformed wire fields and unsupported fields are rejected. |
| FileDescriptorProto decoder, full schema | not extended | `descriptor.decode_file` still rejects nested types, enums, services, options, oneofs and Editions (tests/descriptor.xsh `rejects_unsupported_descriptor_scope`). Use `schema.load` for those. |
| Code generation from .proto | deferred | L2; no generator framework per campaign rules |
| Maps, oneof, presence, evolution in the flat `message` codec | unsupported | Use `typed`, next section. |
| Well-known types (Timestamp, Duration, wrappers, Any) | done in JSON | See "JSON". On the wire they are plain messages |
| JSON mapping | done, without extensions | See "JSON" |


## Typed messages from a descriptor set

`schema.load` reads the FileDescriptorSet that `protoc` writes, and `typed`
encodes and decodes its messages. Everything marked done is compared with the
references by [typed_test.go](dev/oracle/typed_test.go), which `dev/oracle xgrpc`
runs, and by the goldens in [tests/typed.xsh](tests/typed.xsh).

| Feature | Status |
|---|---|
| Messages, fields, enums, oneofs, maps, services and methods of a set | done. 100 messages, 525 fields, 14 enums and 1 service equal Go `protodesc`, and so do the 195 messages of the conformance schemas |
| Nested messages, with merge of repeated occurrences at any depth | done |
| Enums, open (proto3) and closed (proto2, or by feature) | done |
| Maps, with absent, repeated and reordered keys and values | done |
| Oneof, last member wins, message members merge | done |
| Repeated, packed and unpacked, each accepted for the other | done |
| Explicit and implicit presence, proto3 `optional` | done |
| proto2 required fields | done, checked in both directions, against Go only |
| proto2 groups | done |
| Unknown fields and groups, kept in order and written after known ones | done |
| Bounds | descriptor set 1 MiB, 4,096 types, 32 nested types, 8 MiB of scope names repeated by the declarations inside them. Message 4 MiB and 100 levels by default |
| Edition 2023 | done: field presence, enum type, repeated encoding and message encoding, set by a file, field or enum, and refused where protoc refuses them, except as listed below. UTF-8 is always checked, whatever `utf8_validation` says |
| Other editions | unsupported, `SchemaError.Unsupported` |
| MessageSet types | done on the wire: items in any order, merged by type id, written as items. The message of an item stays bytes, so damage inside it is not seen. No JSON form |
| Extension values | kept as unknown fields, not typed. Declarations are ignored |
| Default values, options other than `packed`, `map_entry` and `message_set_wire_format` | ignored |
| Well-known types | plain messages, apart from their JSON form |
| Text format, code generation, `.proto` parsing | not attempted |

The comparison uses protoc 37.1, Go `dynamicpb` v1.36.12, and the pinned pure
Python runtime through upstream's own `conformance/conformance_python.py`. That
program only knows the official test messages, so the three lane schemas in
`fixtures/typed` are compared with Go alone. For each row the verdict, a text of
every value and the re-encoded bytes as Go reads them must agree. Python is
compared through its verdict and its re-encoded bytes.

| Rows | Go | Python |
|---|---:|---:|
| Named cases, valid and invalid | 112 | 90 |
| Seeded messages from Go, with shuffled fields, changed packing and unknown fields | 1,250 | 500 |
| Seeded messages that XSH builds and encodes | 750 | 300 |
| Seeded messages with one or two damaged bytes | 600 | 600 |
| Seeded messages of edition 2023 types, 300 from Go and 150 from XSH | 450 | 0 |

The references disagree with each other, or with XSH, in nine places. The test
names each one, and any other difference fails it. Numbers of closed enums are
compared with a copy of the input whose unrecognized numbers and map entries
were moved to unknown fields on the wire, so the unknown bytes must match too.

| Input | XSH | Go | Python |
|---|---|---|---|
| Invalid UTF-8 in a proto2 string | rejects, `Str` holds UTF-8 only | keeps it | rejects |
| Varint above 64 bits | rejects | rejects | drops the bits |
| Tag of six bytes or more | rejects, as upstream's suite requires | accepts | accepts |
| Field number above 536,870,911 | rejects | rejects | accepts |
| More than 100 levels | rejects | allows 10,000 | rejects |
| Unknown group at level 100 | accepts | accepts | rejects |
| Unrecognized number of a closed enum | unknown field | keeps it in the field | unknown field |
| The same in a map value | whole entry becomes an unknown field, like C++ in `Proto2UnknownEnumThrowsAwayUnknownData` of the pinned `map_test.inc` | keeps it | uses zero |
| NaN with a sign, a payload or a clear quiet bit | writes the canonical `0000c07f` or `000000000000f87f` | keeps the bits | writes the canonical one |

XSH cannot keep the bits: `bytes.pack_float` writes one NaN and no other call
gives the bits of a `Float`. `show.text` prints `nan` for all of them.

### Invalid descriptor sets

protoc does not write these, but `schema.load` takes any bytes. `TestTypedSchemaVerdicts`
in [schema_test.go](dev/oracle/schema_test.go) compares 66 small sets with Go `protodesc`
and with protoc, which reads a set through its C++ descriptor pool.
`TestTypedRejectedSchemas` compares 16 more with Go. Of the 66, `schema.load` refuses 41.
Go or protoc refuses each of those too.

Refused as `SchemaError.Invalid`:

- names that are not identifiers, and any full name, package or file name that is
  declared twice, extensions included;
- an import that is not in the set;
- a proto3 field that is required, a group or of a closed enum, and an extension
  range in proto3;
- `proto3_optional` outside proto3 or on a field that is not optional;
- a oneof without fields or with a foreign field between its members;
- numbers that are reserved or in an extension range, reserved names, and ranges
  that overlap, are empty or leave the allowed numbers;
- a map field whose entry type is not the one protoc makes: same scope, name from
  the field, `key` = 1 and `value` = 2, both optional and outside a oneof;
- features on a message or oneof, `field_presence` of a oneof member or repeated
  field, implicit presence of a message or closed enum, and a packing or message
  encoding on a field that cannot have it. Go accepts most of these and applies some.
- in an edition, group types, required labels and the `packed` option, which Go accepts;
- enums without values, with an alias but not `allow_alias`, or open with a first
  value other than zero.

Go or protoc refuses these, and `schema.load` accepts them. The test has each one:

- a type from a file that is not imported, files that import each other, and an
  import that is listed twice;
- a MessageSet with fields. The type is refused when used;
- extension declarations that do not fit, such as a number outside the ranges.
  Only their names are read;
- a default value that does not parse;
- in an enum: a value without a number, which counts as zero, reserved numbers and
  names, `allow_alias` without an alias, and names that differ only by the enum's name;
- two fields with one JSON name;
- a proto2 group whose type has another name or scope;
- `proto3_optional` without its oneof. The field then has implicit presence, as in Go;
- an unused map entry type with other fields, and an entry with nested types;
- a feature of a service, method, enum value or extension range, which is ignored,
  and `message_encoding` on a map field, which has no effect.

This list comes from reading Go's `desc_validate.go` and from the probes. It may lack
a rule that only protoc has.

A name is repeated by every declaration inside its scope. A set of 359 KB with one name of
200,000 bytes and 10,000 fields once took 3.9 GB. It is now `SchemaError.TooLarge` at a
peak of 41 MB, as much as a small set needs.

Field order is ascending and map entries follow their key text. This is not a
canonical form, and other runtimes may order bytes differently.

Loading the 34 KB set of official and lane schemas takes 2.81 billion
instructions on `fefd5975`, 10% more than before the checks above. An empty set, with
the start of the program, takes 0.40 billion and is not counted. Decoding, encoding and printing one official proto3 message
of 35 bytes then takes 18.2 million, counted by callgrind on `fefd5975` over 97
copies. No reference was timed.

Decoding takes time in proportion to the input. 16,000 unpacked `bool` items,
48 KB, take 1.1 s of processor time, 0.3 s of which load the schemas. They took
25 s when each append copied the list. [tests/growth.xsh](tests/growth.xsh)
compares allocated bytes at 400, 800 and 1,600 repetitions of nine shapes. It
would not see a store that walks a map without allocating. One case has a higher
bound: a singular group that occurs again is scanned for its end before it is
read, so nested ones are scanned once for each level, at most 100 times.

The flat `message` codec is stricter than the references in two ways that
`typed` is not: it rejects a field with another wire type instead of keeping it
as unknown, and a varint above 32 bits in a 32-bit field instead of truncating.

## JSON

`protojson.encode` writes a typed message by the ProtoJSON mapping: JSON names,
enums by name, 64-bit integers as strings, bytes as padded base64, `NaN`,
`Infinity` and `-Infinity` as strings, maps as objects, and the forms of Any,
Timestamp, Duration, FieldMask, Struct, Value, ListValue, the nine wrappers and
NullValue. Floats have the fewest digits that read back as the same binary32 or
binary64 number.

| Case | What `encode` does |
|---|---|
| Absent fields | left out. There is no option to write them, or to keep proto names or enum numbers |
| Unknown fields, and so extension values | left out |
| MessageSet types | refused in both directions, like Go |
| Timestamp or Duration out of range, or nanoseconds with the wrong sign | refused |
| FieldMask path that would not read back | refused |
| Value without a kind, or with a number that is not finite | refused, like Go. C++ leaves out an empty Value |
| Any whose type is not in the pool, or whose URL has no `/` | refused |
| Empty in an Any | `{"@type": ...}`. Go adds `"value":{}`, which upstream's C++ reader refuses |
| Limits | those of `typed`: 4 MiB of output and 100 levels by default, counted as on the wire |

`protojson.decode` reads the same forms. It also takes proto field names, enum
numbers, numbers in strings, whole numbers with a point or an exponent, and base64 of
either alphabet with or without padding. `ignore_unknown` passes over unknown members
and enum names.

| Case | What `decode` does |
|---|---|
| Text | strict RFC 8259. Comments, trailing commas, bare names and lone surrogates are refused |
| A member twice, also once by each of its names, or two members of a oneof | refused. Upstream also allows the last one to win |
| `null` | an absent field, but a value in a Value or a NullValue. Refused in lists and maps of other types |
| Integers out of range or not whole, and floats that round to infinity | refused |
| Number that a closed enum lacks | refused, or passed over with `ignore_unknown`, like Python. Go keeps it |
| Extensions, `"[name]"` | unknown |
| `float` | rounded twice, through binary64. A text just beside the middle of two binary32 numbers may give the farther one |
| Two fields with one JSON name | the first keeps it |
| Limits | 4 MiB of text and 100 levels by default, counted as on the wire. So what is read can be encoded |

[json_test.go](dev/oracle/json_test.go) compares both directions with Go `protojson`
v1.36.12.

| Rows | Count | Result |
|---|---:|---|
| Seeded messages, written | 1,500 | 1,331 written by both, 169 refused by both |
| Texts that Go wrote, with several of its options, read | 1,096 | the same message |
| Scalars, map keys, special forms and bad syntax, read | 4,647 | 1,229 read by both, 36 by Go only |
| Texts that Go wrote, with one or two damaged places, read | 2,109 | 175 read by both, the others refused by both |

Written pairs are the same document, where numbers are compared as exact fractions, so
the digits must agree too. Go also reads the same message from both, with the sign of
each zero. Messages that were read are compared by a text of every value, or by their
JSON when the bytes inside an Any have another order.

XSH reads nothing that Go refuses. The 36 texts that only Go reads are named in the
test: a number that ends in `e`, map keys such as `01` and `+1`, line breaks in base64,
durations such as `.5s`, timestamps with a comma or a short hour, a year 0 whose offset
leads to year 1, a type URL without `/`, numbers that a closed enum lacks, a group by the
name of its type, and one float that is rounded twice.

[tests/protojson.xsh](tests/protojson.xsh) holds 93 more rows from Go, 46 written and
47 read, a third of them refused. Reading and writing take memory traffic in proportion to
the text, which [tests/growth.xsh](tests/growth.xsh) checks for four shapes. A list of
8,000 objects, 64 KB, takes 2.3 s to read and write.

## Conformance suite

[fixtures/conformance.xsh](fixtures/conformance.xsh) is a testee for upstream's
conformance protocol: a length and a `ConformanceRequest` on stdin, a length and a
`ConformanceResponse` on stdout. **The official runner has not been used.** It is a
C++ program that needs the headers of abseil-cpp and jsoncpp, which are not in the
pinned archives.

[suite_test.go](dev/oracle/suite_test.go) replaces it. It takes the cases of
`binary_json_conformance_suite.cc` at the pinned commit, with upstream's names,
bytes and levels, from two places. Those that build a Protobuf payload are copied by
hand. The JSON cases are read from the C++ file itself by
[json_cases_test.go](dev/oracle/json_cases_test.go), which fails on a call that it does
not understand. Two loops, five messages built in C++ and 28 validators are written
again in Go.

Go judges the answers where upstream uses C++. A Protobuf answer is parsed with
`dynamicpb` and compared as a message. A JSON answer is handled as upstream does it:
it is parsed back, here with `protojson`, and the resulting message is compared with
the expected one. For the validator cases it is read as strict JSON, without duplicate
names, and the validator looks at the values.

Upstream's Python testee is run on all 6,290 cases of types with a pinned schema. It passes
6,109 and fails 181, and these are exactly the cases that upstream's
`failure_list_python.txt` names. So each name on that list exists here, and each other
case has the answer that upstream's runtime gives. This cannot show that the hand
copy is complete.

The test pins every count of both runs, so a case cannot disappear unnoticed. A skip counts
only for a type that Go cannot judge. Any other skip is a failure. Go refuses MessageSet
types, so the test takes those answers apart itself and lets Go compare the message in
the item.

| 6,358 cases | Required | Recommended | All |
|---|---:|---:|---:|
| Passed, Protobuf input | 3,293 | 1,040 | 4,333 |
| Passed, JSON input | 1,404 | 550 | 1,954 |
| Skipped, editions 2026 and unstable | 38 | 30 | 68 |
| Failed | 0 | 3 | 3 |

All three failures concern extensions, which are unknown fields here.
`Recommended.Editions.ProtobufInput.RejectInvalidUtf8.String.Extension` needs to know that
one holds text, and the Python runtime fails it too. The other two are
`JsonInput.FieldNameExtension` for proto2 and its edition form.

Not included: every case with text format input, and upstream's performance
cases, which its runner only runs on request. One case failed at first,
`BadTag_OverlongVarint`: a tag of more than five bytes was accepted. It is now
rejected, although Go and Python accept it.

## gRPC / HTTP/2 (denominator)

Audited again on 2026-12-22 against XSH `origin/master`
`b91c6889659985f5b560ac37ddaea509fe7ff306`. All net sources cited here are at that
commit. `N` stands for `crates/xsh-net/src`, `R` for `src/runtime/eval/lowered_run`.
The surface that a script sees is the same in the pinned `fefd5975`, except that
`tls_accept` has since gained a TLS version argument.

| Feature | Status | Evidence |
|---|---|---|
| gRPC length-prefixed message framing | done | tests/frame.xsh: roundtrip, compressed and oversized rejection, partial tail |
| HTTP/2 frame header (9 bytes) | done | tests/frame.xsh: http2_frame_header_roundtrip |
| HTTP/2 client requests | internal only | `net.start` (`R/module_net.rs:114`), `net.request_many` and `net.download_many` (`src/runtime/eval/modules/net.rs:205,299`) use a client that offers `h2` through TLS ALPN (`N/lib.rs:824-826`). `net.request` and `net.download` (`R/module_net.rs:171,397`), `net.upload` (`N/runtime.rs:335`) and `net.open` (`N/runtime.rs:292`, `N/response_stream.rs:158`) use HTTP/1.1 |
| Cleartext HTTP/2 client (h2c) | blocker | The only protocol XSH ever sets is `Http1Only` (`N/lib.rs:839-841`). The transport crate already has `Protocol::Http2Only`, which uses prior knowledge on plaintext origins (`h12tiny-client` 0.9.0, `src/lib.rs:225-235,1517-1522`). XSH does not offer it |
| Several streams, streamed request bodies | blocker | No stream handle. A request body is one complete buffer, `Full<Bytes>` (`N/lib.rs:813`). `HttpStream` has `read` and `close`, `NetJob` has `wait` and `cancel` |
| Response trailers, and so `grpc-status` | blocker | All three response loops keep data frames and drop the rest: `N/lib.rs:1145`, `N/lib.rs:1378`, `N/response_stream.rs:175`. Neither `NetResponse` (`N/lib.rs:739-754`) nor the script's record (`src/modules/net.rs:388-406`) has a field for trailers |
| HTTP/2 flow control | hidden | The transport does it. A script only sees `max_body_bytes` and the 256 KiB buffer of `net.open` (`N/response_stream.rs:15,129-138`), which is HTTP/1.1 |
| HTTP/2 server | blocker | A server gets a raw TCP or TLS stream (`R/module_net_socket.rs:240-278`) and one parser, for HTTP/1.1 heads (`N/request_head.rs:20-53`). `tests/http2_exposure.xsh` shows that it rejects the HTTP/2 preface. The TLS configuration sets no ALPN protocol (`N/tls_server.rs:45-59`), so a client that requires `h2` cannot use it |
| Cancelling one stream | partial | `NetJob.cancel` drops one request and leaves its siblings alone (`tests/xsh/stdlib/net.xsh:873`). There is no reset reason |
| HPACK | missing | `xsht api search:hpack` and `search:huffman` find nothing, like `http2`, `h2`, `h2c`, `alpn` and `multiplex` |
| Unary and streaming RPC, metadata, status, deadlines, compression | not attempted | They need the rows above |

### Would raw TCP be enough for a unary echo?

Yes for a demonstration. `net.listen`, `accept`, `recv`, `send` and the byte tools
can carry cleartext HTTP/2, and nothing in the runtime prevents it. This is a
reading of the API, no such server was run. A server for one unary call at a time
needs, by RFC 9113 and RFC 7541:

- the preface, a SETTINGS exchange with acknowledgements, and answers to PING;
- HEADERS with CONTINUATION, padding and priority fields, RST_STREAM and GOAWAY;
- an HPACK decoder with the 61-entry static table, the 257-entry Huffman code and
  a dynamic table, because the peer chooses the encoding. Dropping a header block
  without decoding it breaks every later one. The encoder may use plain literals;
- send windows for the connection and the stream, the peer's initial window and
  its changes, and WINDOW_UPDATE for received data. An echo below 16 KiB fits in
  one frame and the first window, but a second one on the connection may not;
- one loop that serves reads and timers, since `send` blocks and there is no wait
  on several sockets (FB-6).

The Rust crate that XSH already ships has 3,753 lines for HPACK alone, not
counting its test directory. The smallest honest XSH version would be a second HTTP/2 stack that
XSH could never use, slower and less tested than the one it links.

It belongs in XSH. `laputa-h2-futures-lite` 0.4.20-beta.2 is already linked and has
what gRPC needs (`src/server.rs`, and in `src/share.rs` `send_trailers` 344,
`send_reset` 355, `trailers` 417, `release_capacity` 532). In order of cost:

1. Return response trailers from `net.start` and `net.open`.
2. Let a request choose the protocol: automatic, HTTP/1.1, or HTTP/2 with prior
   knowledge. With step 1 this gives a unary gRPC client over cleartext.
3. A server that yields streams with request headers, a readable body, a response
   that takes chunks and trailers, and a reset.

The lane then maps metadata, status and deadlines, and uses `frame.xsh` for
messages. grpc-go is pinned by commit only and is not in the module cache, so its
source and modules must be fetched before any comparison. Go 1.27.5 itself serves
and calls cleartext HTTP/2 with trailers (`http.Protocols.SetUnencryptedHTTP2`),
which is an offline peer for the transport, not for gRPC.

## Golden evidence

Vectors in `tests/wire.xsh` were generated offline with Go 1.27.5 +
`google.golang.org/protobuf v1.36.12` (module cache, `GOPROXY=off`)
via `encoding/protowire` and `types/known/wrapperspb`. The separate tip check exercises five inputs against the pure Python
runtime and generated schemas from the locked protobuf source. It covers
the RepeatedScalarSelectsLast and premature EOF rules from
conformance/binary_json_conformance_suite.cc using TestAllTypesProto3,
two packed mixtures and nested merging. The suite above goes further.

Run `dev/check oracle-xgrpc` from the root. The [oracle launcher](../../dev/oracle)
verifies the source and generator archives, generates the proto3 test modules
and checks the edition defaults against the lock before running Python and Go.

The generated defaults module supplies the bytes expected by the upstream
python_edition_defaults.py.template. The compiler is release 37.1. The
runtime and schemas are at the pinned tip.

The independent duplicate vectors use Go Protobuf v1.36.12. Run
`cd dev/oracle && GOWORK=off GOPROXY=off GOTOOLCHAIN=local go test -count=1`
with the locked module cached and `-skip Typed`, because those tests need the
protoc that `dev/oracle` unpacks. Both implementations reduce 08010802 to
0802 and merge separate FieldOptions payloads into 420410011801.
The same offline oracle test pins packed fixed32/fixed64/sfixed32/sfixed64/f32/f64
goldens in `tests/message.xsh`, including negative sfixed64 boundaries and
packed length-multiple rejection. `dev/oracle/float_boundary_test.go` pins the
exact binary32/binary64 boundary, ties-to-even rounding, and finite-above-1e308
bits asserted by `tests/wire.xsh` and `tests/message.xsh`.
The opaque codec defers validation of nested bytes to the child schema.
`dev/oracle/descriptor_golden_test.go` pins three Go `descriptorpb.FileDescriptorProto`
encodings from the same locked module cache: a proto3 file with messages and
fields (int32, repeated string, message type reference), a proto2 file with a
required field and absent package, and a minimal file with absent syntax and
package. `tests/descriptor.xsh` consumes those exact byte sequences and
also rejects malformed and out-of-scope descriptor fields.

The descriptor decoder rejects inputs above 64 KiB before wire decoding.
Omitted package, syntax and type name fields yield null. Empty strings
remain distinct from omission. Syntax uses Empty, Proto2 and Proto3.

## Full-width integers

`dev/check oracle-xgrpc` compares 4,096 deterministic high/low word pairs
with Go `protowire`. Each row checks the unsigned varint and the ZigZag
encoding of the same signed bit pattern. The native fixture also verifies
decoding, byte counts and the inverse mapping. Run `xsh fixtures/words.xsh`
in this lane for the raw rows. In `dev/oracle` run `go run ./cmd/words`
for the independent reference.

## Test counts

- `.tools/xsht check projects/xgrpc` — clean.
- `.tools/xsht test` (from `projects/xgrpc`) — **87 passed, 0 failed**:
  20 wire, 18 message, 6 frame, 8 descriptor, 23 typed, 8 protojson, 1 growth, 3 http2_exposure
  (`tests/http2_exposure.xsh`: HTTP/2 preface and SETTINGS frame rejected by
  the HTTP/1.1 head parser, HTTP/1.1 gRPC-shaped head accepted).
