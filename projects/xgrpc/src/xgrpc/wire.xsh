##! Protobuf wire primitives: varint, tags, fixed32/64, length-delimited.

use bytes

## error (see module docs).
export error WireError =
  Truncated |
  TooLong |
  BadWireType(wire: Int) |
  BadFieldNumber(number: Int) |
  NegativeLength(length: Int) |
  Overflow |
  BadUtf8 |
  InvalidEnumValue(value: Int) |
  Undecodable

## enum (see module docs).
export enum WireValue {
    Varint(Int, Int),
    Fixed64(Int, Int),
    Fixed32(Int),
    Payload(Bytes),
}

## type (see module docs).
export type Field = {number: Int, wire: WireValue, raw: Bytes}

## type (see module docs).
export type VarintResult = {hi: Int, lo: Int, size: Int}

## One decoded field plus the bytes it consumed.
export type DecodedField = {field: Field, size: Int}

## Decode one varint from `data`, returning the unsigned 64-bit bit
## pattern as an (hi, lo) pair and the byte count consumed.
export pure decode_varint(data: Bytes) -> Result[VarintResult, WireError] {
  var value_hi = 0
  var value_lo = 0
  var place_hi = 0
  var place_lo = 1
  var index = 0
  while index < data.len() {
    fail .TooLong() when index == 10
    let byte = data.byte_at(index) ?? 0
    fail .TooLong() when index == 9 and byte > 1
    let term_hi = place_hi * (byte % 128) + place_lo * (byte % 128) / 4294967296
    let term_lo = place_lo * (byte % 128) % 4294967296
    let total_lo = value_lo + term_lo
    let carry = total_lo / 4294967296
    value_hi = value_hi + term_hi + carry
    value_lo = total_lo % 4294967296
    index += 1
    return Ok(VarintResult(hi: value_hi, lo: value_lo, size: index)) when byte < 128
    let scaled = place_lo * 128
    place_hi = place_hi * 128 + scaled / 4294967296
    place_lo = scaled % 4294967296
  }

  Err(.Truncated())
}

pure byte_or_fail(result: Result[Bytes, Error]) -> Result[Bytes, WireError] {
  if let Ok(v) = result {
    Ok(v)
  } else {
    Err(.Undecodable())
  }
}

## pure (see module docs).
## Encode an unsigned 64-bit bit pattern as a minimal varint.
export pure encode_varint(hi: Int, lo: Int) -> Result[Bytes, WireError] {
  fail .Overflow() when hi < 0 or hi > 4294967295 or lo < 0 or lo > 4294967295
  var h = hi
  var l = lo
  let out: List[Bytes] = collect {
    loop {
      let digit = l % 128
      let next_hi = h / 128
      let next_lo = h % 128 * 33554432 + l / 128
      let byte_result = bytes.from_ints([if next_hi == 0 and next_lo == 0 { digit } else { digit + 128 }])
      let digit_byte = byte_or_fail(byte_result)?
      yield digit_byte
      h = next_hi
      l = next_lo
      break when h == 0 and l == 0
    }
  }

  Ok(bytes.concat(out))
}

## Encode a field tag for `number` and `wire` (0, 1, 2, or 5).
export pure encode_tag(number: Int, wire: Int) -> Result[Bytes, WireError] {
  fail .BadFieldNumber(number:) when number < 1 or number > 536870911
  fail .BadWireType(wire:) when wire != 0 and wire != 1 and wire != 2 and wire != 5
  encode_varint(0, number * 8 + wire)
}

## pure (see module docs).
export pure encode_length_delimited(number: Int, payload: Bytes) -> Result[Bytes, WireError] {
  let tag = encode_tag(number, 2)?
  Ok(bytes.concat([tag, encode_varint(payload.len() / 4294967296, payload.len() % 4294967296)?, payload]))
}

## pure (see module docs).
## Encode an unsigned 64-bit bit pattern as a minimal varint.
export pure encode_varint_field(number: Int, hi: Int, lo: Int) -> Result[Bytes, WireError] {
  Ok(bytes.concat([encode_tag(number, 0)?, encode_varint(hi, lo)?]))
}

## pure (see module docs).
export pure decode_field(data: Bytes) -> Result[DecodedField, WireError] {
  let tag = decode_varint(data)?
  let number = tag_value_div8(tag)
  let wire = tag_value_mod8(tag)
  fail .BadFieldNumber(number:) when number < 1 or number > 536870911
  fail .BadWireType(wire:) when wire != 0 and wire != 1 and wire != 2 and wire != 5
  let head = tag.size
  var size = head
  var value: WireValue = Fixed32(0)
  if wire == 0 {
    let v = decode_varint(data.slice(head, data.len() - head))?
    value = Varint(v.hi, v.lo)
    size = head + v.size
  } else if wire == 1 {
    fail .Truncated() when data.len() - head < 8
    let raw = data.slice(head, 8)
    value = Fixed64(fixed64_hi(raw), fixed64_lo(raw))
    size = head + 8
  } else if wire == 5 {
    fail .Truncated() when data.len() - head < 4
    let raw = data.slice(head, 4)
    value = Fixed32(fixed32_bits(raw))
    size = head + 4
  } else {
    let length = decode_varint(data.slice(head, data.len() - head))?
    fail .NegativeLength(length: length.lo) when length.hi != 0
    fail .Truncated() when length.lo > data.len() - head - length.size
    value = Payload(data.slice(head + length.size, length.lo))
    size = head + length.size + length.lo
  }

  Ok(DecodedField(field: Field(number:, wire: value, raw: data.slice(0, size)), size:))
}

## pure (see module docs).
export pure decode_all(data: Bytes) -> Result[List[Field], WireError] {
  var offset = 0
  let fields: List[Field] = collect {
    while offset < data.len() {
      let next = decode_field(data.slice(offset, data.len() - offset))?
      yield next.field
      offset += next.size
    }
  }

  Ok(fields)
}

pure fixed64_hi(data: Bytes) -> Int {
  var result = 0
  var i = 7
  while i >= 4 {
    result = result * 256 + (data.byte_at(i) ?? 0)
    i -= 1
  }

  result
}

pure fixed64_lo(data: Bytes) -> Int {
  var result = 0
  var i = 3
  while i >= 0 {
    result = result * 256 + (data.byte_at(i) ?? 0)
    i -= 1
  }

  result
}

pure fixed32_bits(data: Bytes) -> Int {
  var result = 0
  var i = 3
  while i >= 0 {
    result = result * 256 + (data.byte_at(i) ?? 0)
    i -= 1
  }

  result
}

## pure (see module docs).
export pure encode_fixed32_bytes(bits: Int) -> Result[Bytes, WireError] {
  var remaining = bits
  var i = 0
  let out: List[Bytes] = collect {
    while i < 4 {
      let b_result = bytes.from_ints([remaining % 256])
      let b = byte_or_fail(b_result)?
      yield b
      remaining = remaining / 256
      i += 1
    }
  }

  Ok(bytes.concat(out))
}

## pure (see module docs).
export pure encode_fixed64_bytes(hi: Int, lo: Int) -> Result[Bytes, WireError] {
  var remaining = lo
  var out = []
  var i = 0
  while i < 4 {
    let b_result = bytes.from_ints([remaining % 256])
    let b = byte_or_fail(b_result)?
    out += [b]
    remaining = remaining / 256
    i += 1
  }

  var h = hi
  var j = 0
  while j < 4 {
    let b_result = bytes.from_ints([h % 256])
    let b = byte_or_fail(b_result)?
    out += [b]
    h = h / 256
    j += 1
  }

  Ok(bytes.concat(out))
}

## pure (see module docs).
export pure encode_fixed64(number: Int, hi: Int, lo: Int) -> Result[Bytes, WireError] {
  fail .Overflow() when hi < 0 or hi > 4294967295 or lo < 0 or lo > 4294967295
  Ok(bytes.concat([encode_tag(number, 1)?, encode_fixed64_bytes(hi, lo)?]))
}

## pure (see module docs).
export pure encode_fixed32(number: Int, bits: Int) -> Result[Bytes, WireError] {
  fail .Overflow() when bits < 0 or bits > 4294967295
  Ok(bytes.concat([encode_tag(number, 5)?, encode_fixed32_bytes(bits)?]))
}

## pure (see module docs).
export pure fixed32_to_float(bits: Int) -> Result[Float, WireError] {
  let raw = encode_fixed32_bytes(bits)?
  if let Ok(v) = bytes.unpack_float(raw, 0, "binary32", "little") {
    Ok(v)
  } else {
    Err(.Undecodable())
  }
}

## pure (see module docs).
export pure fixed64_to_float(hi: Int, lo: Int) -> Result[Float, WireError] {
  let raw = encode_fixed64_bytes(hi, lo)?
  if let Ok(v) = bytes.unpack_float(raw, 0, "binary64", "little") {
    Ok(v)
  } else {
    Err(.Undecodable())
  }
}

pure tag_value_div8(tag: VarintResult) -> Int {
  tag.hi / 8 + tag.hi % 8 * 536870912 + tag.lo / 8
}

pure tag_value_mod8(tag: VarintResult) -> Int {
  tag.lo % 8
}

## pure (see module docs).
export pure zigzag32(hi: Int, lo: Int) -> Result[Int, WireError] {
  fail .Overflow() when hi != 0 or lo > 4294967295
  if lo % 2 == 0 { Ok(lo / 2) } else { Ok(-(lo / 2) - 1) }
}

## type (see module docs).
export type ZigzagPair = {hi: Int, lo: Int}

## Zigzag-encode a signed 32-bit integer as a varint pair.
export pure zigzag32_encode(value: Int) -> Result[ZigzagPair, WireError] {
  fail .Overflow() when value < -2147483648 or value > 2147483647
  if value >= 0 { Ok({hi: 0, lo: value * 2}) } else { Ok({hi: 0, lo: -value * 2 - 1}) }
}

## pure (see module docs).
## Zigzag-decode a varint pair as a signed 64-bit integer.
export pure zigzag64(hi: Int, lo: Int) -> Result[Int, WireError] {
  fail .Overflow() when hi < 0 or hi > 4294967295 or lo < 0 or lo > 4294967295
  let half_hi = hi / 2
  let half_lo = hi % 2 * 2147483648 + lo / 2
  return Ok(half_hi * 4294967296 + half_lo) when lo % 2 == 0

  -(half_hi * 4294967296 + half_lo) - 1
}

## Zigzag-encode a signed 64-bit integer as a varint pair.
export pure zigzag64_encode(value: Int) -> Result[ZigzagPair, WireError] {
  if value >= 0 {
    let q = value / 4294967296
    let r = value % 4294967296
    Ok(ZigzagPair(hi: q * 2 + r * 2 / 4294967296, lo: r * 2 % 4294967296))
  } else {
    let mag = -(value + 1)
    let q = mag / 4294967296
    let r = mag % 4294967296
    let doubled_hi = q * 2 + r * 2 / 4294967296
    let doubled_lo = r * 2 % 4294967296
    if doubled_lo == 4294967295 {
      Ok(ZigzagPair(hi: doubled_hi + 1, lo: 0))
    } else {
      Ok(ZigzagPair(hi: doubled_hi, lo: doubled_lo + 1))
    }
  }
}

## Interpret a varint pair as a signed 32-bit integer (two's complement).
export pure varint_to_int32(hi: Int, lo: Int) -> Result[Int, WireError] {
  fail .Overflow() when lo > 4294967295 or (hi != 0 and hi != 4294967295)
  if lo >= 2147483648 { Ok(lo - 4294967296) } else { Ok(lo) }
}

## pure (see module docs).
## Interpret a varint pair as a signed 64-bit integer (two's complement).
export pure varint_to_int64(hi: Int, lo: Int) -> Result[Int, WireError] {
  fail .Overflow() when hi < 0 or hi > 4294967295 or lo < 0 or lo > 4294967295
  if hi >= 2147483648 {
    let k = 4294967296 - hi
    if k == 2147483648 { Ok(-9223372036854775807 - 1 + lo) } else { Ok(lo - k * 4294967296) }
  } else {
    Ok(hi * 4294967296 + lo)
  }
}

## Encode a signed 32-bit integer as a varint field (sign-extended).
export pure encode_int32_field(number: Int, value: Int) -> Result[Bytes, WireError] {
  fail .Overflow() when value < -2147483648 or value > 2147483647
  if value < 0 {
    encode_varint_field(number, 4294967295, value + 4294967296)
  } else {
    encode_varint_field(number, 0, value)
  }
}

## Split a signed integer into unsigned high and low two's-complement words.
export pure int64_bits(value: Int) -> ZigzagPair {
  if value < 0 {
    let inverted = -1 - value
    ZigzagPair(hi: 4294967295 - inverted / 4294967296, lo: 4294967295 - inverted % 4294967296)
  } else {
    ZigzagPair(hi: value / 4294967296, lo: value % 4294967296)
  }
}

## Encode an int64 field as a two's-complement varint.
export pure encode_int64_field(number: Int, value: Int) -> Result[Bytes, WireError] {
  let bits = int64_bits(value)
  encode_varint_field(number, bits.hi, bits.lo)
}

## pure (see module docs).
export pure encode_uint32_field(number: Int, value: Int) -> Result[Bytes, WireError] {
  fail .Overflow() when value < 0 or value > 4294967295
  encode_varint_field(number, 0, value)
}

## pure (see module docs).
export pure encode_uint64_field(number: Int, hi: Int, lo: Int) -> Result[Bytes, WireError] {
  encode_varint_field(number, hi, lo)
}

## pure (see module docs).
export pure encode_enum_field(number: Int, value: Int) -> Result[Bytes, WireError] {
  encode_int32_field(number, value)
}

## pure (see module docs).
export pure encode_bool_field(number: Int, value: Bool) -> Result[Bytes, WireError] {
  encode_varint_field(number, 0, if value { 1 } else { 0 })
}

pure unwrap_int(result: Result[Int, Error]) -> Result[Int, WireError] {
  if let Ok(v) = result {
    Ok(v)
  } else {
    Err(.Undecodable())
  }
}

## Pack a binary64 float into its (hi, lo) bit pattern. Finite values
## round-trip through fixed64_to_float; NaN and infinities encode as
## canonical bit patterns.
export pure float_to_fixed64(value: Float) -> Result[ZigzagPair, WireError] {
  guard value == value else { return Ok(ZigzagPair(hi: 2146959360, lo: 0)) }
  return Ok(ZigzagPair(hi: 2146435072, lo: 0)) when value > 1.7976931348623157e308
  return Ok(ZigzagPair(hi: 4293918720, lo: 0)) when value < -1.7976931348623157e308
  if value == 0.0 {
    guard ! (1.0 / value < -1.0e308) else {
      return Ok(ZigzagPair(hi: 2147483648, lo: 0))
    }

    return Ok(ZigzagPair(hi: 0, lo: 0))
  }

  let sign = if value < 0.0 { 1 } else { 0 }
  let magnitude = if value < 0.0 { -value } else { value }
  return pack64_subnormal(magnitude, sign) when magnitude < 2.2250738585072014e-308

  let exponent_result = magnitude.log(2.0).floor()
  fail .Undecodable() when exponent_result is Err(_)
  var exponent = unwrap_int(exponent_result)?
  var scaled = magnitude / 2.0.pow(exponent.float())
  while scaled < 1.0 {
    exponent -= 1
    scaled = magnitude / 2.0.pow(exponent.float())
  }

  while scaled >= 2.0 {
    exponent += 1
    scaled = magnitude / 2.0.pow(exponent.float())
  }

  let fraction_result = ((scaled - 1.0) * 4503599627370496.0).round()
  fail .Undecodable() when fraction_result is Err(_)
  let fraction = unwrap_int(fraction_result)?
  let biased = exponent + 1023
  let hi = sign * 2147483648 + biased * 1048576 + fraction / 4294967296
  Ok(ZigzagPair(hi:, lo: fraction % 4294967296))
}

## Pack a binary32 float into its bit pattern. Finite values round-trip
## through fixed32_to_float; NaN and infinities encode as canonical bit
## patterns. Rounding matches binary32 ties-to-even.
export pure float_to_fixed32(value: Float) -> Result[Int, WireError] {
  guard value == value else { return Ok(2143289344) }
  return Ok(2139095040) when value >= 3.4028235677973366e38
  return Ok(4286578688) when value <= -3.4028235677973366e38
  if value == 0.0 {
    guard ! (1.0 / value < -1.0e308) else { return Ok(2147483648) }
    return Ok(0)
  }

  let sign = if value < 0.0 { 1 } else { 0 }
  let magnitude = if value < 0.0 { -value } else { value }
  return pack32_subnormal(magnitude, sign) when magnitude < 1.1754943508222875e-38

  let exponent_result = magnitude.log(2.0).floor()
  fail .Undecodable() when exponent_result is Err(_)
  var exponent = unwrap_int(exponent_result)?
  var scaled = magnitude / 2.0.pow(exponent.float())
  while scaled < 1.0 {
    exponent -= 1
    scaled = magnitude / 2.0.pow(exponent.float())
  }

  while scaled >= 2.0 {
    exponent += 1
    scaled = magnitude / 2.0.pow(exponent.float())
  }

  let fraction = round_ties_even((scaled - 1.0) * 8388608.0)?
  Ok(sign * 2147483648 + (exponent + 127) * 8388608 + fraction)
}

pure pack64_subnormal(magnitude: Float, sign: Int) -> Result[ZigzagPair, WireError] {
  let scaled = magnitude / 2.0.pow(-1074.0)
  let fraction_result = scaled.round()
  fail .Undecodable() when fraction_result is Err(_)
  let fraction = unwrap_int(fraction_result)?
  Ok(ZigzagPair(hi: sign * 2147483648 + fraction / 4294967296, lo: fraction % 4294967296))
}

pure pack32_subnormal(magnitude: Float, sign: Int) -> Result[Int, WireError] {
  let scaled = magnitude / 2.0.pow(-149.0)
  let fraction = round_ties_even(scaled)?
  Ok(sign * 2147483648 + fraction)
}

pure round_ties_even(value: Float) -> Result[Int, WireError] {
  let floor_result = value.floor()
  fail .Undecodable() when floor_result is Err(_)
  let lower = unwrap_int(floor_result)?
  let remainder = value - lower.float()
  return Ok(lower + 1) when remainder > 0.5
  return Ok(lower) when remainder < 0.5
  if lower % 2 == 0 { Ok(lower) } else { Ok(lower + 1) }
}

## The wire type number of a decoded value.
export pure wire_type_of(value: WireValue) -> Int {
  match value {
    Varint(_, _) => 0
    Fixed64(_, _) => 1
    Fixed32(_) => 5
    Payload(_) => 2
  }
}

## The (hi, lo) pair of a varint value, or null for other kinds.
export pure varint_pair_of(value: WireValue) -> ZigzagPair? {
  if let Varint(hi, lo) = value {
    ZigzagPair(hi:, lo:)
  } else {
    null
  }
}

## The bit pattern of a fixed32 value, or null for other kinds.
export pure fixed32_bits_of(value: WireValue) -> Int? {
  if let Fixed32(bits) = value {
    bits
  } else {
    null
  }
}

## The (hi, lo) pair of a fixed64 value, or null for other kinds.
export pure fixed64_pair_of(value: WireValue) -> ZigzagPair? {
  if let Fixed64(hi, lo) = value {
    ZigzagPair(hi:, lo:)
  } else {
    null
  }
}

## The payload of a length-delimited value, or null for other kinds.
export pure payload_of(value: WireValue) -> Bytes? {
  if let Payload(data) = value {
    data
  } else {
    null
  }
}
