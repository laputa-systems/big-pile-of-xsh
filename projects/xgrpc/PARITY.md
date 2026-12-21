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
| Descriptor full schema (nested messages, enums, services, extensions, options, json_name, oneof, source info, Editions) | deferred (explicitly rejected) | tests/descriptor.xsh `rejects_unsupported_descriptor_scope`; out of scope for this slice |
| Code generation from .proto | deferred | L2; no generator framework per campaign rules |
| Maps, oneof, presence, evolution | unsupported | `MessageError.Unsupported` for message kind; maps/oneof have no schema representation yet |
| Well-known types (Timestamp, Duration, wrappers, Any) | deferred | L2; wrapperspb goldens verified at wire level only |
| JSON mapping | deferred | out of L1 scope |

## gRPC / HTTP/2 (denominator)

| Feature | Status | Evidence |
|---|---|---|
| gRPC length-prefixed message framing | done | tests/frame.xsh: grpc_message_framing_roundtrip, compressed/oversized rejection, partial-tail |
| HTTP/2 frame header (9 bytes) | done | tests/frame.xsh: http2_frame_header_roundtrip |
| HTTP/2 client transport (internal one-shot only) | partial (blocker) | `xsh-net` builds an Auto client with TLS ALPN `h2,http/1.1` ([crates/xsh-net/Cargo.toml:17,25](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/Cargo.toml#L17); [crates/xsh-net/src/lib.rs:785-842](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/lib.rs#L785-L842)) used only by `net.start`, `net.request_many`, and `net.download_many`; `net.request`/`download`/`upload`/`open` force HTTP/1.1 ([src/runtime/eval/lowered_run/module_net.rs:167-172,395-397](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/eval/lowered_run/module_net.rs#L167-L172); [crates/xsh-net/src/runtime.rs:282-293,334-336](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/runtime.rs#L282-L293); `response_stream.rs:147-158`). No public protocol/h2c selection. See FEEDBACK.md F-01. |
| Multiplexed HTTP/2 streams / HPACK | deferred (blocker) | No public stream or HPACK API; `xsht api module:net` has 16 functions, and `xsht api search:http2`, `search:h2`, `search:hpack`, `search:multiplex` are missing. `HttpStream` has only `read`/`close`; `NetJob` only `wait`/`cancel`. |
| HTTP/2 flow control | deferred (blocker) | No per-stream/connection window or backpressure API; only `max_body_bytes` and a 256 KiB response buffer ([crates/xsh-net/src/response_stream.rs:15,129-138](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/response_stream.rs#L15)). Smolith's `laputa-h2-futures-lite` exposes `FlowControl`/`SendStream` capacity but is not reachable from XSH. |
| HTTP/2 trailers | deferred (blocker) | Response loops keep only `Frame::into_data()` ([crates/xsh-net/src/lib.rs:1140-1161](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/lib.rs#L1140-L1161)); `NetResponse` (`:739-754`) and the XSH response record ([src/modules/net.rs:388-406](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/modules/net.rs#L388-L406)) have no trailers field, and `ResponseStream` returns only body bytes/end. gRPC status/message trailers cannot be read. |
| HTTP/2 server (TLS ALPN/h2c) | deferred (blocker) | Only raw TCP plus HTTP/1.1 `net.parse_request_head` ([crates/xsh-net/src/request_head.rs:1-57](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/request_head.rs#L1-L57)); server TLS configures no ALPN ([crates/xsh-net/src/tls_server.rs:21-52](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/tls_server.rs#L21-L52)). Probe `tests/http2_exposure.xsh` shows the RFC 9113 client preface and a binary SETTINGS header are rejected as `MalformedHead`. |
| HTTP/2 cancellation / reset | partial (blocker) | `NetJob.cancel` cancels the whole job; no stream-id, RST_STREAM reason, or deadline mapping. Backend test [tests/xsh/stdlib/net.xsh:873-913](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/tests/xsh/stdlib/net.xsh#L873-L913) covers sibling-safe cancellation; smolith `SendStream::send_reset`/`poll_reset` and trailer accessors (`src/share.rs:376,392,438,448`) are not exposed. |
| Unary / streaming RPC client & server | deferred | Blocked on HTTP/2 stream/trailer/server API; codec + framing are the reusable parts |
| Metadata, status, trailers, deadlines, cancellation | deferred | Need transport stream/trailer/cancel API |
| TLS, compression (gzip) | deferred | Need transport; no custom crypto planned |

Placement contract (FEEDBACK.md F-01): HTTP/2 framing, HPACK, multiplexed
streams, flow control, trailers, per-stream cancellation and client/server
negotiation belong in the generic XSH `net` transport, reusing smolith's
`laputa-h2-futures-lite`/h12tiny substrate. xgrpc owns only gRPC message
framing, header/trailer status mapping, stream loops and deadline -> cancel
mapping. The audit compared XSH `origin/master`
`23549eaf87f398df9a298ec649d8a96bcfa37cc7` with the pinned
`7c95adff24bae1f83d050945f2c0d57d4fd6b5cb`; the cited net paths are identical
between them.

## Golden evidence

Vectors in `tests/wire.xsh` were generated offline with Go 1.27.5 +
`google.golang.org/protobuf v1.36.12` (module cache, `GOPROXY=off`)
via `encoding/protowire` and `types/known/wrapperspb`. The separate tip check exercises five inputs against the pure Python
runtime and generated schemas from the locked protobuf source. It covers
the RepeatedScalarSelectsLast and premature EOF rules from
conformance/binary_json_conformance_suite.cc using TestAllTypesProto3,
two packed mixtures and nested merging. The full suite remains open.

Run `dev/check oracle-xgrpc` from the root. The [oracle launcher](../../dev/oracle)
verifies the source and generator archives, generates the proto3 test modules
and checks the edition defaults against the lock before running Python and Go.

The generated defaults module supplies the bytes expected by the upstream
python_edition_defaults.py.template. The compiler is release 37.1. The
runtime and schemas are at the pinned tip.

The independent duplicate vectors use Go Protobuf v1.36.12. Run
`cd dev/oracle && GOWORK=off GOPROXY=off GOTOOLCHAIN=local go test -count=1`
with the locked module cached. Both implementations reduce 08010802 to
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
- `.tools/xsht test` (from `projects/xgrpc`) — **53 passed, 0 failed**:
  19 wire, 17 message, 6 frame, 8 descriptor, 3 http2_exposure
  (`tests/http2_exposure.xsh`: HTTP/2 preface and SETTINGS frame rejected by
  the HTTP/1.1 head parser, HTTP/1.1 gRPC-shaped head accepted).
