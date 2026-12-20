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
  assert message.decode(schema, bytes.from_ints([8, 128])?) is Err(_)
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
