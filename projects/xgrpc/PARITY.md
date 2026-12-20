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
| Descriptor parsing (FileDescriptorProto) | deferred | L2; needs .proto toolchain fixtures |
| Code generation from .proto | deferred | L2; no generator framework per campaign rules |
| Maps, oneof, presence, evolution | unsupported | `MessageError.Unsupported` for message kind; maps/oneof have no schema representation yet |
| Well-known types (Timestamp, Duration, wrappers, Any) | deferred | L2; wrapperspb goldens verified at wire level only |
| JSON mapping | deferred | out of L1 scope |

## gRPC / HTTP/2 (denominator)

| Feature | Status | Evidence |
|---|---|---|
| gRPC length-prefixed message framing | done | tests/frame.xsh: grpc_message_framing_roundtrip, compressed/oversized rejection, partial-tail |
| HTTP/2 frame header (9 bytes) | done | tests/frame.xsh: http2_frame_header_roundtrip |
| HTTP/2 state machine, HPACK, flow control | deferred | No XSH HTTP/2 substrate exists (smolith h2 is Rust-only). See FEEDBACK.md F-01. |
| Unary / streaming RPC client & server | deferred | Blocked on HTTP/2 substrate; codec + framing are the reusable parts |
| Metadata, status, trailers, deadlines, cancellation | deferred | Need transport |
| TLS, compression (gzip) | deferred | Need transport; no custom crypto planned |

## Golden evidence

Vectors in `tests/wire.xsh` were generated offline with Go 1.27.5 +
`google.golang.org/protobuf v1.36.12` (module cache, `GOPROXY=off`)
via `encoding/protowire` and `types/known/wrapperspb`. The separate tip check exercises five inputs against the pure Python
runtime and generated schemas from the locked protobuf source. It covers
the RepeatedScalarSelectsLast and premature EOF rules from
conformance/binary_json_conformance_suite.cc using TestAllTypesProto3,
two packed mixtures and nested merging. The full suite remains open.

Verify the GitHub source tarball and protoc archive against the lock.
In a disposable extraction of that commit, put the locked protoc on PATH,
set ORACLE to the absolute path of dev/oracle/conformance.py and run

```sh
protoc -Isrc --edition_defaults_out=defaults src/google/protobuf/descriptor.proto
python3.14 -c 'print("_PROTOBUF_INTERNAL_PYTHON_EDITION_DEFAULTS =",repr(open("defaults","rb").read()))' > python/google/protobuf/internal/python_edition_defaults.py
protoc -Isrc --python_out=python src/google/protobuf/descriptor.proto src/google/protobuf/wrappers.proto src/google/protobuf/any.proto src/google/protobuf/duration.proto src/google/protobuf/empty.proto src/google/protobuf/field_mask.proto src/google/protobuf/struct.proto src/google/protobuf/timestamp.proto src/google/protobuf/test_messages_proto3.proto
PYTHONPATH="$PWD/python" PROTOCOL_BUFFERS_PYTHON_IMPLEMENTATION=python python3.14 "$ORACLE"
```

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

## Test counts

- `.tools/xsht check projects/xgrpc` — clean (6 files).
- `.tools/xsht test` (from `projects/xgrpc`) — **40 passed, 0 failed**:
  17 wire, 17 message, 6 frame.
