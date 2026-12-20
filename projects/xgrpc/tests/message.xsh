##! Schema codec: typed fields, packed/unpacked equivalence, unknowns.

use bytes
use xgrpc.message
use xgrpc.wire

pure demo_schema() -> message.Schema {
  message.Schema(
    name: "Demo",
    fields: [
      message.FieldDesc(number: 1, name: "id", kind: message.Int32),
      message.FieldDesc(number: 2, name: "name", kind: message.StrKind),
      message.FieldDesc(number: 3, name: "score", kind: message.F32),
      message.FieldDesc(number: 4, name: "weight", kind: message.F64),
      message.FieldDesc(number: 5, name: "active", kind: message.Boolean),
      message.FieldDesc(number: 6, name: "tags", kind: message.StrKind, repeated: true),
      message.FieldDesc(number: 7, name: "scores", kind: message.Int32, repeated: true, packed: true),
      message.FieldDesc(number: 8, name: "delta", kind: message.Sint32),
      message.FieldDesc(number: 9, name: "blob", kind: message.BytesKind),
      message.FieldDesc(number: 10, name: "kind", kind: message.EnumKind),
      message.FieldDesc(number: 11, name: "inner", kind: message.Nested, type_name: "Inner"),
    ],
  )
}

test encode_decode_roundtrip_all_kinds {
  let schema = demo_schema()
  let entries = [
    message.Entry(field: schema.fields[0], value: message.Number(300)),
    message.Entry(field: schema.fields[1], value: message.Text("hello")),
    message.Entry(field: schema.fields[2], value: message.Real(1.5)),
    message.Entry(field: schema.fields[3], value: message.Real(3.14159)),
    message.Entry(field: schema.fields[4], value: message.Flag(true)),
    message.Entry(field: schema.fields[5], value: message.Repeated([message.Text("a"), message.Text("b")])),
    message.Entry(
      field: schema.fields[6],
      value: message.Repeated([message.Number(1), message.Number(2), message.Number(300)]),
    ),
    message.Entry(field: schema.fields[7], value: message.Number(-2)),
    message.Entry(field: schema.fields[8], value: message.Blob(bytes.from_ints([0, 255])?)),
    message.Entry(field: schema.fields[9], value: message.EnumValue(3)),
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
  let encoded = message.encode(schema, [message.Entry(field: schema.fields[0], value: message.Number(-1))])?
  assert encoded.hex() == "08ffffffffffffffffff01"
  let decoded = message.decode(schema, encoded)?
  assert decoded.values[0].value == message.Number(-1)
}

test wrong_wire_type_is_rejected {
  let schema = demo_schema()
  assert message.decode(schema, bytes.from_ints([9, 0, 0, 0, 0, 0, 0, 0, 0])?) is Err(_)
}

test duplicate_singular_is_rejected {
  let schema = demo_schema()
  let dup = bytes.from_ints([8, 1, 8, 2])?
  assert message.decode(schema, dup) is Err(_)
}

test invalid_utf8_string_is_rejected {
  let schema = demo_schema()
  let bad = bytes.from_ints([18, 2, 255, 254])?
  assert message.decode(schema, bad) is Err(_)
}

test sint32_zigzag_roundtrip {
  let schema = demo_schema()
  for value in [-2147483648, -2, -1, 0, 1, 2, 2147483647] {
    let encoded = message.encode(schema, [message.Entry(field: schema.fields[7], value: message.Number(value))])?
    let decoded = message.decode(schema, encoded)?
    assert decoded.values[0].value == message.Number(value)
  }
}
