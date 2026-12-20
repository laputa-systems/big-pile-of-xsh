##! Schema-driven protobuf message codec built on xgrpc.wire.

use bytes
use xgrpc.wire

## Why a message could not be encoded or decoded.
export error MessageError =
  Wire(error: wire.WireError) |
  TypeMismatch(field: Str) |
  BadPacked(field: Str) |
  WrongWireType(field: Str, expected: Int, actual: Int) |
  Unsupported(kind: Str)

## One scalar kind. `enum` and `message` use the field's `type_name`.
export enum Kind {
    Int32,
    Int64,
    UInt32,
    UInt64,
    Sint32,
    Sint64,
    Fixed32,
    Fixed64,
    Sfixed32,
    Sfixed64,
    F32,
    F64,
    Boolean,
    StrKind,
    BytesKind,
    EnumKind,
    Nested,
}

## One field descriptor.
export type FieldDesc = {
  number: Int,
  name: Str,
  kind: Kind,
  repeated: Bool = false,
  packed: Bool = false,
  type_name: Str = "",
}

## A message schema: its name and fields in declaration order.
export type Schema = {name: Str, fields: List[FieldDesc]}

## One typed field value.
export enum Value {
    Number(Int),
    Unsigned(Int, Int),
    Real(Float),
    Flag(Bool),
    Text(Str),
    Blob(Bytes),
    EnumValue(Int),
    Message(Bytes),
    Repeated(List[Value]),
}

## One decoded field entry.
export type Entry = {field: FieldDesc, value: Value}

## A decoded message: one entry per present field, plus unknown fields.
export type Decoded = {schema: Schema, values: List[Entry], unknown: List[wire.Field]}

pure lift_wire(error: wire.WireError) -> MessageError {
  .Wire(error:)
}

pure lift_bytes(result: Result[Bytes, wire.WireError]) -> Result[Bytes, MessageError] {
  match result {
    Ok(v) => Ok(v)
    Err(e) => Err(lift_wire(e))
  }
}

pure lift_int(result: Result[Int, wire.WireError]) -> Result[Int, MessageError] {
  match result {
    Ok(v) => Ok(v)
    Err(e) => Err(lift_wire(e))
  }
}

pure lift_float(result: Result[Float, wire.WireError]) -> Result[Float, MessageError] {
  match result {
    Ok(v) => Ok(v)
    Err(e) => Err(lift_wire(e))
  }
}

pure lift_pair(result: Result[wire.ZigzagPair, wire.WireError]) -> Result[wire.ZigzagPair, MessageError] {
  match result {
    Ok(v) => Ok(v)
    Err(e) => Err(lift_wire(e))
  }
}

pure lift_fields(result: Result[List[wire.Field], wire.WireError]) -> Result[List[wire.Field], MessageError] {
  match result {
    Ok(v) => Ok(v)
    Err(e) => Err(lift_wire(e))
  }
}

## The canonical empty message value (no fields set).
export pure empty(schema: Schema) -> Decoded {
  Decoded(schema:, values: [], unknown: [])
}

## Find a field descriptor by number.
export pure find_field(schema: Schema, number: Int) -> FieldDesc? {
  for field in schema.fields {
    return field when field.number == number
  }

  null
}

## The text of a string value, or null for other kinds.
export pure text_of(value: Value) -> Str? {
  if let Text(text) = value { text } else { null }
}

## The integer of a number or enum value, or null for other kinds.
export pure int_of(value: Value) -> Int? {
  match value {
    Number(n) => n
    EnumValue(n) => n
    else => null
  }
}

## The payload of a nested message value, or null for other kinds.
export pure payload_of(value: Value) -> Bytes? {
  if let Message(payload) = value { payload } else { null }
}

## Encode one scalar value (non-repeated, non-message) as a field.
export pure encode_scalar(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  match field.kind {
    Int32 => encode_int32(field, value)
    Int64 => encode_int64(field, value)
    UInt32 => encode_uint32(field, value)
    UInt64 => encode_uint64(field, value)
    Sint32 => encode_sint32(field, value)
    Sint64 => encode_sint64(field, value)
    Fixed32 => encode_fixed32(field, value)
    Fixed64 => encode_fixed64(field, value)
    Sfixed32 => encode_sfixed32(field, value)
    Sfixed64 => encode_sfixed64(field, value)
    F32 => encode_float(field, value)
    F64 => encode_double(field, value)
    Boolean => encode_bool(field, value)
    StrKind => encode_string(field, value)
    BytesKind => encode_bytes(field, value)
    EnumKind => encode_enum(field, value)
    Nested => Err(.Unsupported(kind: "message"))
  }
}

## Encode a message from its entries in schema order.
export pure encode(schema: Schema, entries: List[Entry]) -> Result[Bytes, MessageError] {
  for entry in entries {
    fail .TypeMismatch(field: entry.field.name) when find_field(schema, entry.field.number) != entry.field
  }

  var out = [encode_one(entry.field, entry.value)? for entry in entries]
  Ok(bytes.concat(out))
}

pure encode_one(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if field.kind == Nested {
    return if let Message(payload) = value {
      lift_bytes(wire.encode_length_delimited(field.number, payload))
    } else {
      Err(.TypeMismatch(field: field.name))
    }
  }

  if field.repeated {
    if value is Repeated(_) {
      return if let Repeated(items) = value {
        encode_repeated(field, items)
      } else {
        Err(.TypeMismatch(field: field.name))
      }
    }

    return encode_scalar(field, value)
  }

  encode_scalar(field, value)
}

pure encode_repeated(field: FieldDesc, items: List[Value]) -> Result[Bytes, MessageError] {
  return encode_packed(field, items) when field.packed

  var out = [encode_scalar(field, item)? for item in items]
  Ok(bytes.concat(out))
}

pure encode_packed(field: FieldDesc, items: List[Value]) -> Result[Bytes, MessageError] {
  var body = [encode_scalar_body(field, item)? for item in items]
  lift_bytes(wire.encode_length_delimited(field.number, bytes.concat(body)))
}

pure encode_scalar_body(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  let full = encode_scalar(field, value)?
  let tag_size = lift_bytes(wire.encode_tag(field.number, expected_wire(field.kind)))?.len()
  Ok(full.slice(tag_size, full.len() - tag_size))
}

pure expected_wire(kind: Kind) -> Int {
  match kind {
    Fixed64 | Sfixed64 | F64 => 1
    Fixed32 | Sfixed32 | F32 => 5
    StrKind | BytesKind | Nested => 2
    else => 0
  }
}

pure encode_int32(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Number(n) = value {
    lift_bytes(wire.encode_int32_field(field.number, n))
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_int64(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Number(n) = value {
    lift_bytes(wire.encode_int64_field(field.number, n))
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_uint32(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  match value {
    Unsigned(hi, lo) => {
      guard hi == 0 else { fail .Wire(error: .Overflow()) }
      lift_bytes(wire.encode_uint32_field(field.number, lo))
    }
    Number(n) => lift_bytes(wire.encode_uint32_field(field.number, n))
    else => Err(.TypeMismatch(field: field.name))
  }
}

pure encode_uint64(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  match value {
    Unsigned(hi, lo) => lift_bytes(wire.encode_uint64_field(field.number, hi, lo))
    Number(n) => {
      guard n >= 0 else { fail .Wire(error: .Overflow()) }
      lift_bytes(wire.encode_uint64_field(field.number, n / 4294967296, n % 4294967296))
    }
    else => Err(.TypeMismatch(field: field.name))
  }
}

pure encode_sint32(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Number(n) = value {
    let z = lift_pair(wire.zigzag32_encode(n))?
    lift_bytes(wire.encode_varint_field(field.number, z.hi, z.lo))
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_sint64(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Number(n) = value {
    let z = lift_pair(wire.zigzag64_encode(n))?
    lift_bytes(wire.encode_varint_field(field.number, z.hi, z.lo))
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_fixed32(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  match value {
    Unsigned(hi, lo) => {
      guard hi == 0 else { fail .Wire(error: .Overflow()) }
      lift_bytes(wire.encode_fixed32(field.number, lo))
    }
    Number(n) => lift_bytes(wire.encode_fixed32(field.number, n))
    else => Err(.TypeMismatch(field: field.name))
  }
}

pure encode_fixed64(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  match value {
    Unsigned(hi, lo) => lift_bytes(wire.encode_fixed64(field.number, hi, lo))
    Number(n) => {
      guard n >= 0 else { fail .Wire(error: .Overflow()) }
      lift_bytes(wire.encode_fixed64(field.number, n / 4294967296, n % 4294967296))
    }
    else => Err(.TypeMismatch(field: field.name))
  }
}

pure encode_sfixed32(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Number(n) = value {
    fail .Wire(error: .Overflow()) when n < -2147483648 or n > 2147483647
    if n < 0 {
      lift_bytes(wire.encode_fixed32(field.number, n + 4294967296))
    } else {
      lift_bytes(wire.encode_fixed32(field.number, n))
    }
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_sfixed64(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Number(n) = value {
    let bits = wire.int64_bits(n)
    lift_bytes(wire.encode_fixed64(field.number, bits.hi, bits.lo))
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_float(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Real(f) = value {
    let bits = lift_int(wire.float_to_fixed32(f))?
    lift_bytes(wire.encode_fixed32(field.number, bits))
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_double(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Real(f) = value {
    let pair = lift_pair(wire.float_to_fixed64(f))?
    lift_bytes(wire.encode_fixed64(field.number, pair.hi, pair.lo))
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_bool(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Flag(b) = value {
    lift_bytes(wire.encode_bool_field(field.number, b))
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_string(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Text(s) = value {
    lift_bytes(wire.encode_length_delimited(field.number, bytes.from_text(s)))
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_bytes(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  if let Blob(b) = value {
    lift_bytes(wire.encode_length_delimited(field.number, b))
  } else {
    Err(.TypeMismatch(field: field.name))
  }
}

pure encode_enum(field: FieldDesc, value: Value) -> Result[Bytes, MessageError] {
  match value {
    EnumValue(n) => lift_bytes(wire.encode_enum_field(field.number, n))
    Number(n) => lift_bytes(wire.encode_enum_field(field.number, n))
    else => Err(.TypeMismatch(field: field.name))
  }
}

## Decode a message from wire bytes against a schema.
export pure decode(schema: Schema, data: Bytes) -> Result[Decoded, MessageError] {
  let fields = lift_fields(wire.decode_all(data))?
  var values: List[Entry] = []
  var unknown: List[wire.Field] = []
  var positions: Map[Int] = {}
  for raw in fields {
    if let desc = find_field(schema, raw.number) {
      let decoded = decode_field_value(desc, raw)?
      if desc.repeated {
        values += [Entry(desc, decoded)]
      } else if let Ok(i) = positions.get(f"{raw.number}") {
        var merged = decoded
        if let Message(payload) = decoded {
          if let Message(previous) = values[i].value {
            merged = Message(bytes.concat([previous, payload]))
          }
        }

        values[i] = Entry(desc, merged)
      } else {
        positions[f"{raw.number}"] = values.len()
        values += [Entry(desc, decoded)]
      }
    } else {
      unknown += [raw]
    }
  }

  Ok(Decoded(schema:, values:, unknown:))
}

pure decode_field_value(field: FieldDesc, raw: wire.Field) -> Result[Value, MessageError] {
  let wire_type = wire.wire_type_of(raw.wire)
  return decode_packed(field, raw) when field.repeated and expected_wire(field.kind) != 2 and wire_type == 2

  if wire_type != expected_wire(field.kind) {
    fail .WrongWireType(field: field.name, expected: expected_wire(field.kind), actual: wire_type)
  }

  decode_scalar(field, raw)
}

pure decode_packed(field: FieldDesc, raw: wire.Field) -> Result[Value, MessageError] {
  if let payload = wire.payload_of(raw.wire) {
    let width = expected_wire(field.kind)
    return decode_packed_varints(field, payload) when width == 0
    return decode_packed_fixed32(field, payload) when width == 5
    return decode_packed_fixed64(field, payload) when width == 1
    fail .BadPacked(field: field.name)
  }

  Err(.BadPacked(field: field.name))
}

pure decode_packed_varints(field: FieldDesc, payload: Bytes) -> Result[Value, MessageError] {
  var offset = 0
  let items: List[Value] = collect {
    while offset < payload.len() {
      let next = lift_varint(wire.decode_varint(payload.slice(offset, payload.len() - offset)))?
      yield decode_packed_scalar(field, next)?
      offset += next.size
    }
  }

  Ok(Repeated(items))
}

pure decode_packed_fixed32(field: FieldDesc, payload: Bytes) -> Result[Value, MessageError] {
  fail .BadPacked(field: field.name) when payload.len() % 4 != 0
  var offset = 0
  let items: List[Value] = collect {
    while offset < payload.len() {
      let bits = unpack_fixed32(payload.slice(offset, 4), field)?
      yield decode_fixed32_bits(field, bits)?
      offset += 4
    }
  }

  Ok(Repeated(items))
}

pure decode_packed_fixed64(field: FieldDesc, payload: Bytes) -> Result[Value, MessageError] {
  fail .BadPacked(field: field.name) when payload.len() % 8 != 0
  var offset = 0
  let items: List[Value] = collect {
    while offset < payload.len() {
      let pair = unpack_fixed64(payload.slice(offset, 8), field)?
      yield decode_fixed64_bits(field, pair)?
      offset += 8
    }
  }

  Ok(Repeated(items))
}

pure unpack_fixed32(slice: Bytes, field: FieldDesc) -> Result[Int, MessageError] {
  if let Ok(bits) = bytes.unpack_le(slice, 4) {
    Ok(bits)
  } else {
    Err(.BadPacked(field: field.name))
  }
}

pure unpack_fixed64(slice: Bytes, field: FieldDesc) -> Result[wire.ZigzagPair, MessageError] {
  let lo_result = bytes.unpack_le(slice[..4], 4)
  let hi_result = bytes.unpack_le(slice[4..8], 4)
  if let Ok(lo) = lo_result {
    if let Ok(hi) = hi_result {
      return Ok(wire.ZigzagPair(hi:, lo:))
    }
  }

  Err(.BadPacked(field: field.name))
}

pure decode_fixed32_bits(field: FieldDesc, bits: Int) -> Result[Value, MessageError] {
  match field.kind {
    Fixed32 => Ok(Unsigned(0, bits))
    Sfixed32 => if bits >= 2147483648 { Ok(Number(bits - 4294967296)) } else { Ok(Number(bits)) }
    F32 => Ok(Real(lift_float(wire.fixed32_to_float(bits))?))
    else => Err(.BadPacked(field: field.name))
  }
}

pure decode_fixed64_bits(field: FieldDesc, pair: wire.ZigzagPair) -> Result[Value, MessageError] {
  match field.kind {
    Fixed64 => Ok(Unsigned(pair.hi, pair.lo))
    Sfixed64 => Ok(Number(lift_int(wire.varint_to_int64(pair.hi, pair.lo))?))
    F64 => Ok(Real(lift_float(wire.fixed64_to_float(pair.hi, pair.lo))?))
    else => Err(.BadPacked(field: field.name))
  }
}

pure lift_varint(result: Result[wire.VarintResult, wire.WireError]) -> Result[wire.VarintResult, MessageError] {
  match result {
    Ok(v) => Ok(v)
    Err(e) => Err(lift_wire(e))
  }
}

pure decode_packed_scalar(field: FieldDesc, v: wire.VarintResult) -> Result[Value, MessageError] {
  match field.kind {
    Int32 => Ok(Number(lift_int(wire.varint_to_int32(v.hi, v.lo))?))
    Int64 => Ok(Number(lift_int(wire.varint_to_int64(v.hi, v.lo))?))
    UInt32 => Ok(Unsigned(0, uint32_bits(wire.ZigzagPair(hi: v.hi, lo: v.lo))?))
    UInt64 => Ok(Unsigned(v.hi, v.lo))
    Sint32 => Ok(Number(lift_int(wire.zigzag32(v.hi, v.lo))?))
    Sint64 => Ok(Number(lift_int(wire.zigzag64(v.hi, v.lo))?))
    Boolean => Ok(Flag(v.lo != 0))
    EnumKind => Ok(EnumValue(lift_int(wire.varint_to_int32(v.hi, v.lo))?))
    else => Err(.BadPacked(field: field.name))
  }
}

pure uint32_bits(v: wire.ZigzagPair) -> Result[Int, MessageError] {
  guard v.hi == 0 else { fail .Wire(error: .Overflow()) }
  Ok(v.lo)
}

pure decode_scalar(field: FieldDesc, raw: wire.Field) -> Result[Value, MessageError] {
  match field.kind {
    Int32 => {
      let v = wire_pair(raw)?
      Ok(Number(lift_int(wire.varint_to_int32(v.hi, v.lo))?))
    }
    Int64 => {
      let v = wire_pair(raw)?
      Ok(Number(lift_int(wire.varint_to_int64(v.hi, v.lo))?))
    }
    UInt32 => {
      let v = wire_pair(raw)?
      Ok(Unsigned(0, uint32_bits(v)?))
    }
    UInt64 => {
      let v = wire_pair(raw)?
      Ok(Unsigned(v.hi, v.lo))
    }
    Sint32 => {
      let v = wire_pair(raw)?
      Ok(Number(lift_int(wire.zigzag32(v.hi, v.lo))?))
    }
    Sint64 => {
      let v = wire_pair(raw)?
      Ok(Number(lift_int(wire.zigzag64(v.hi, v.lo))?))
    }
    Fixed32 => decode_fixed32_bits(field, fixed32_bits(raw)?)
    Fixed64 => decode_fixed64_bits(field, fixed64_pair(raw)?)
    Sfixed32 => decode_fixed32_bits(field, fixed32_bits(raw)?)
    Sfixed64 => decode_fixed64_bits(field, fixed64_pair(raw)?)
    F32 => decode_fixed32_bits(field, fixed32_bits(raw)?)
    F64 => decode_fixed64_bits(field, fixed64_pair(raw)?)
    Boolean => {
      let v = wire_pair(raw)?
      Ok(Flag(v.lo != 0))
    }
    StrKind => {
      let payload = payload_bytes(raw)?
      if let Ok(s) = payload.utf8() {
        Ok(Text(s))
      } else {
        Err(.Wire(error: .BadUtf8()))
      }
    }
    BytesKind => Ok(Blob(payload_bytes(raw)?))
    EnumKind => {
      let v = wire_pair(raw)?
      Ok(EnumValue(lift_int(wire.varint_to_int32(v.hi, v.lo))?))
    }
    Nested => Ok(Message(payload_bytes(raw)?))
  }
}

pure wire_pair(raw: wire.Field) -> Result[wire.ZigzagPair, MessageError] {
  if let pair = wire.varint_pair_of(raw.wire) { return Ok(pair) }
  Err(.WrongWireType(field: "", expected: 0, actual: wire.wire_type_of(raw.wire)))
}

pure fixed32_bits(raw: wire.Field) -> Result[Int, MessageError] {
  if let bits = wire.fixed32_bits_of(raw.wire) { return Ok(bits) }
  Err(.WrongWireType(field: "", expected: 5, actual: wire.wire_type_of(raw.wire)))
}

pure fixed64_pair(raw: wire.Field) -> Result[wire.ZigzagPair, MessageError] {
  if let pair = wire.fixed64_pair_of(raw.wire) { return Ok(pair) }
  Err(.WrongWireType(field: "", expected: 1, actual: wire.wire_type_of(raw.wire)))
}

pure payload_bytes(raw: wire.Field) -> Result[Bytes, MessageError] {
  if let data = wire.payload_of(raw.wire) { return Ok(data) }
  Err(.WrongWireType(field: "", expected: 2, actual: wire.wire_type_of(raw.wire)))
}
