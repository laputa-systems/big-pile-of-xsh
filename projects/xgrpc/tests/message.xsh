##! Schema codec: typed fields, packed/unpacked equivalence, unknowns.

use bytes
use xgrpc.message
use xgrpc.wire

pure demo_schema() -> message.Schema {
  message.Schema(
    "Demo",
    [
      message.FieldDesc(1, "id", .Int32),
      message.FieldDesc(2, "name", .StrKind),
      message.FieldDesc(3, "score", .F32),
      message.FieldDesc(4, "weight", .F64),
      message.FieldDesc(5, "active", .Boolean),
      message.FieldDesc(6, "tags", .StrKind, true),
      message.FieldDesc(number: 7, name: "scores", kind: .Int32, repeated: true, packed: true),
      message.FieldDesc(8, "delta", .Sint32),
      message.FieldDesc(9, "blob", .BytesKind),
      message.FieldDesc(10, "kind", .EnumKind),
      message.FieldDesc(number: 11, name: "inner", kind: .Nested, type_name: "Inner"),
    ],
  )
}

pure fixed_schema() -> message.Schema {
  message.Schema(
    "PackedFixed",
    [
      message.FieldDesc(number: 1, name: "f32s", kind: .Fixed32, repeated: true, packed: true),
      message.FieldDesc(number: 2, name: "f64s", kind: .Fixed64, repeated: true, packed: true),
      message.FieldDesc(number: 3, name: "sf32s", kind: .Sfixed32, repeated: true, packed: true),
      message.FieldDesc(number: 4, name: "sf64s", kind: .Sfixed64, repeated: true, packed: true),
      message.FieldDesc(number: 5, name: "floats", kind: .F32, repeated: true, packed: true),
      message.FieldDesc(number: 6, name: "doubles", kind: .F64, repeated: true, packed: true),
    ],
  )
}

test encode_decode_roundtrip_all_kinds {
  let schema = demo_schema()
  let entries = [
    message.Entry(schema.fields[0], .Number(300)),
    message.Entry(schema.fields[1], .Text("hello")),
    message.Entry(schema.fields[2], .Real(1.5)),
    message.Entry(schema.fields[3], .Real(3.14159)),
    message.Entry(schema.fields[4], .Flag(true)),
    message.Entry(schema.fields[5], .Repeated([.Text("a"), .Text("b")])),
    message.Entry(
      schema.fields[6],
      .Repeated([.Number(1), .Number(2), .Number(300)]),
    ),
    message.Entry(schema.fields[7], .Number(-2)),
    message.Entry(schema.fields[8], .Blob(bytes.from_ints([0, 255])?)),
    message.Entry(schema.fields[9], .EnumValue(3)),
  ]
  let encoded = message.encode(schema, entries)?
  let decoded = message.decode(schema, encoded)?
  assert decoded.values.len() == 11
  assert decoded.unknown.is_empty()
  assert message.encode(schema, decoded.values)? == encoded
}

test packed_and_unpacked_decode_identically {
  let schema = demo_schema()
  let packed = bytes.from_ints([58, 4, 1, 2, 172, 2])?
  let unpacked = bytes.from_ints([56, 1, 56, 2, 56, 172, 2])?
  let from_packed = message.decode(schema, packed)?
  let from_unpacked = message.decode(schema, unpacked)?
  assert from_packed.values[0].field.name == "scores"
  assert from_unpacked.values.len() == 3
  assert from_unpacked.values[2].field.name == "scores"
  assert message.encode(schema, from_unpacked.values)? == unpacked
}

test unknown_fields_are_preserved_not_dropped {
  let schema = demo_schema()
  let data = bytes.from_ints([8, 172, 2, 152, 6, 1])?
  let decoded = message.decode(schema, data)?
  assert decoded.values.len() == 1 and decoded.unknown.len() == 1
  assert decoded.unknown[0].number == 99
}

test field_order_is_not_significant {
  let schema = demo_schema()
  let name_first = bytes.from_ints([18, 5, 104, 101, 108, 108, 111, 8, 172, 2])?
  let decoded = message.decode(schema, name_first)?
  assert decoded.values.len() == 2
  assert decoded.values[0].field.name == "name"
  assert decoded.values[1].field.name == "id"
}

test negative_int32_roundtrips_as_ten_bytes {
  let schema = demo_schema()
  let encoded = message.encode(schema, [message.Entry(schema.fields[0], .Number(-1))])?
  assert encoded.hex() == "08ffffffffffffffffff01"
  let decoded = message.decode(schema, encoded)?
  assert decoded.values[0].value == message.Number(-1)
}

test wrong_wire_type_is_rejected {
  let schema = demo_schema()
  assert message.decode(schema, bytes.from_ints([9, 0, 0, 0, 0, 0, 0, 0, 0])?) is Err(_)
}

test duplicate_singular_last_wins {
  let schema = demo_schema()
  let dup = bytes.from_ints([8, 1, 8, 2])?
  let truncated: Result[message.Decoded, message.MessageError] = message.decode(schema, b"\x08\x80")
  assert truncated == Err(message.MessageError.Wire(error: wire.WireError.Truncated()))
  let result = message.decode(schema, dup)?
  assert result.values == [message.Entry(schema.fields[0], .Number(2))]
  let mixed = bytes.from_ints([8, 1, 50, 1, 97, 8, 0, 50, 1, 98])?
  let entries = message.decode(schema, mixed)?.values
  assert entries.len() == 3
  assert entries[0].value == message.Number(0)
  assert entries[1].value == message.Text("a")
  assert entries[2].value == message.Text("b")
  assert message.decode(schema, bytes.from_ints([18, 1, 255, 18, 0])?) is Err(_)
}

test duplicate_nested_merges_payloads {
  let options = message.FieldDesc(8, "options", .Nested)
  let schema = message.Schema("FieldDescriptorProto", [options])
  let data = bytes.from_ints([66, 2, 16, 1, 66, 2, 24, 1])?
  let entries = message.decode(schema, data)?.values
  assert entries.len() == 1
  assert message.encode(schema, entries)?.hex() == "420410011801"
}

test invalid_utf8_string_is_rejected {
  let schema = demo_schema()
  let bad = bytes.from_ints([18, 2, 255, 254])?
  assert message.decode(schema, bad) is Err(_)
}

test sint32_zigzag_roundtrip {
  let schema = demo_schema()
  for value in [-2147483648, -2, -1, 0, 1, 2, 2147483647] {
    let encoded = message.encode(schema, [message.Entry(schema.fields[7], .Number(value))])?
    let decoded = message.decode(schema, encoded)?
    assert decoded.values[0].value == message.Number(value)
  }
}

test empty_message_and_mismatched_descriptor {
  let schema = demo_schema()
  assert message.decode(schema, b"")? == message.empty(schema)
  let bad = message.Entry(message.FieldDesc(1, "id", .StrKind), .Text("wrong"))
  assert message.encode(schema, [bad]) is Err(_)
}

test packed_input_ignores_encoding_preference {
  let field = message.FieldDesc(10, "public_dependency", .Int32, true)
  let schema = message.Schema("FileDescriptorProto", [field])
  let decoded = message.decode(schema, bytes.from_ints([82, 2, 1, 2, 80, 3])?)?
  assert decoded.values == [message.Entry(field, .Repeated([.Number(1), .Number(2)])), message.Entry(field, .Number(3))]
  let mixed = message.decode(schema, bytes.from_ints([80, 1, 82, 2, 2, 3])?)?
  assert mixed.values == [message.Entry(field, .Number(1)), message.Entry(field, .Repeated([.Number(2), .Number(3)]))]
}

test packed_fixed_width_goldens_match_go_oracle {
  let schema = fixed_schema()
  let golden = "0a0801000000ffffffff12100100000000000000ffffffffffffffff1a0cffffffff00000080ffffff7f2220fffffffffffffffffffffffffeffffff0000000000000080ffffffffffffff7f2a0c0000c03f000000c0000050403210000000000000f83f00000000000000c0"
  let entries = [
    message.Entry(schema.fields[0], .Repeated([.Unsigned(0, 1), .Unsigned(0, 4294967295)])),
    message.Entry(schema.fields[1], .Repeated([.Unsigned(0, 1), .Unsigned(4294967295, 4294967295)])),
    message.Entry(schema.fields[2], .Repeated([.Number(-1), .Number(-2147483648), .Number(2147483647)])),
    message.Entry(
      schema.fields[3],
      .Repeated([.Number(-1), .Number(-4294967297), .Number(-9223372036854775807 - 1), .Number(9223372036854775807)]),
    ),
    message.Entry(schema.fields[4], .Repeated([.Real(1.5), .Real(-2.0), .Real(3.25)])),
    message.Entry(schema.fields[5], .Repeated([.Real(1.5), .Real(-2.0)])),
  ]
  let encoded = message.encode(schema, entries)?
  assert encoded.hex() == golden
  let decoded = message.decode(schema, encoded)?
  assert decoded.values.len() == 6
  assert decoded.unknown.is_empty()
  assert decoded.values[0].value == .Repeated([.Unsigned(0, 1), .Unsigned(0, 4294967295)])
  assert decoded.values[1].value == .Repeated([.Unsigned(0, 1), .Unsigned(4294967295, 4294967295)])
  assert decoded.values[2].value == .Repeated([.Number(-1), .Number(-2147483648), .Number(2147483647)])
  assert decoded.values[3].value == .Repeated(
    [
      .Number(-1),
      .Number(-4294967297),
      .Number(-9223372036854775807 - 1),
      .Number(9223372036854775807),
    ],
  )
  assert decoded.values[4].value == .Repeated([.Real(1.5), .Real(-2.0), .Real(3.25)])
  assert decoded.values[5].value == .Repeated([.Real(1.5), .Real(-2.0)])
  assert message.encode(schema, decoded.values)?.hex() == golden
}

test packed_float_boundary_goldens_match_go_oracle {
  let schema = fixed_schema()
  let entries = [
    message.Entry(
      schema.fields[4],
      .Repeated(
        [
          .Real(3.40282355e38),
          .Real(-3.40282355e38),
          .Real(3.4028235677973366e38),
          .Real(-3.4028235677973366e38),
          .Real(1.000000059604644775390625),
          .Real(-1.000000059604644775390625),
          .Real(7.006492321624085e-46),
          .Real(-7.006492321624085e-46),
          .Real(1.1754942106924411e-38),
        ],
      ),
    ),
    message.Entry(
      schema.fields[5],
      .Repeated(
        [
          .Real(1.7976931348623157e308),
          .Real(1.5e308),
          .Real(-1.5e308),
          .Real(-1.7976931348623157e308),
          .Real(1023.9999999999999),
        ],
      ),
    ),
  ]
  let golden = "2a24ffff7f7fffff7fff0000807f000080ff0000803f000080bf0000000000000080ffff7f003228ffffffffffffef7ff0ace1486db3ea7ff0ace1486db3eaffffffffffffffefffffffffffffff8f40"
  let encoded = message.encode(schema, entries)?
  assert encoded.hex() == golden
  let decoded = message.decode(schema, encoded)?
  assert decoded.values.len() == 2
  assert decoded.unknown.is_empty()
  assert message.encode(schema, decoded.values)?.hex() == golden
}

test packed_fixed_decode_ignores_encoding_preference {
  let f32 = message.FieldDesc(number: 1, name: "f32s", kind: .Fixed32, repeated: true, packed: true)
  let f64 = message.FieldDesc(2, "f64s", .Fixed64, true)
  let schema = message.Schema("MixedFixed", [f32, f64])
  let f32_data = bytes.from_ints([13, 7, 0, 0, 0, 10, 8, 8, 0, 0, 0, 9, 0, 0, 0])?
  let decoded32 = message.decode(schema, f32_data)?
  assert decoded32.values == [
    message.Entry(f32, .Unsigned(0, 7)),
    message.Entry(f32, .Repeated([.Unsigned(0, 8), .Unsigned(0, 9)])),
  ]
  assert message.encode(schema, decoded32.values)?.hex() == "0d070000000a080800000009000000"
  let f64_data = bytes.from_ints([18, 8, 10, 0, 0, 0, 0, 0, 0, 0, 17, 11, 0, 0, 0, 0, 0, 0, 0])?
  let decoded64 = message.decode(schema, f64_data)?
  assert decoded64.values == [
    message.Entry(f64, .Repeated([.Unsigned(0, 10)])),
    message.Entry(f64, .Unsigned(0, 11)),
  ]
  assert message.encode(schema, decoded64.values)?.hex() == "110a00000000000000110b00000000000000"
}

test packed_fixed_rejects_malformed_lengths {
  let schema = fixed_schema()
  assert message.decode(schema, bytes.from_ints([10, 3, 1, 2, 3])?) is Err(_)
  assert message.decode(schema, bytes.from_ints([10, 5, 1, 2, 3, 4, 5])?) is Err(_)
  assert message.decode(schema, bytes.from_ints([10, 8, 1, 2, 3, 4])?) is Err(_)
  assert message.decode(schema, bytes.from_ints([18, 4, 1, 2, 3, 4])?) is Err(_)
  assert message.decode(schema, bytes.from_ints([18, 7, 1, 2, 3, 4, 5, 6, 7])?) is Err(_)
  assert message.decode(schema, bytes.from_ints([18, 16, 1, 2, 3, 4])?) is Err(_)
  assert message.decode(schema, bytes.from_ints([42, 3, 1, 2, 3])?) is Err(_)
  assert message.decode(schema, bytes.from_ints([50, 4, 1, 2, 3, 4])?) is Err(_)
  assert message.decode(schema, bytes.from_ints([13, 1, 2, 3])?) is Err(_)
  assert message.decode(schema, bytes.from_ints([17, 1, 2, 3, 4, 5, 6, 7])?) is Err(_)
  let empty = message.decode(schema, bytes.from_ints([10, 0])?)?
  assert empty.values == [message.Entry(schema.fields[0], .Repeated([]))]
}

test duplicate_fixed_singular_last_wins {
  let schema = message.Schema(
    "SingleFixed",
    [
      message.FieldDesc(1, "f32", .Fixed32),
      message.FieldDesc(2, "f64", .Fixed64),
    ],
  )
  let data = bytes.from_ints([13, 1, 0, 0, 0, 13, 2, 0, 0, 0, 17, 1, 0, 0, 0, 0, 0, 0, 0, 17, 2, 0, 0, 0, 0, 0, 0, 0])?
  let decoded = message.decode(schema, data)?
  assert decoded.values == [
    message.Entry(schema.fields[0], .Unsigned(0, 2)),
    message.Entry(schema.fields[1], .Unsigned(0, 2)),
  ]
  assert message.encode(schema, decoded.values)?.hex() == "0d02000000110200000000000000"
}

# dev/oracle/typed_test.go compares the same bytes with Go and Python.
test bool_reads_all_64_bits {
  let decoded = message.decode(demo_schema(), bytes.from_ints([40, 128, 128, 128, 128, 16])?)?
  assert decoded.values[0].value == .Flag(true)
}
