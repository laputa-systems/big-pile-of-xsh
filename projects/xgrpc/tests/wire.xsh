##! Golden wire vectors: varint, fixed, tags, length-delimited.

use bytes
use xgrpc.wire

test varint_150_matches_go_golden {
  let encoded = wire.encode_varint(0, 150)?
  assert encoded.hex() == "9601"
  let decoded = wire.decode_varint(encoded)?
  assert decoded.hi == 0 and decoded.lo == 150 and decoded.size == 2
}

test field_tag_varint_150_matches_go_golden {
  let field = wire.encode_varint_field(1, 0, 150)?
  assert field.hex() == "089601"
  let decoded = wire.decode_field(field)?
  assert decoded.field.number == 1 and decoded.size == 3
}

test fixed32_and_fixed64_match_go_goldens {
  assert wire.encode_fixed32(2, 1069547520)?.hex() == "150000c03f"
  assert wire.encode_fixed64(3, 4609434218613702656 / 4294967296, 4609434218613702656 % 4294967296)?.hex() == "19000000000000f83f"
}

test string_and_bytes_match_go_goldens {
  assert wire.encode_length_delimited(4, bytes.from_text("hello"))?.hex() == "220568656c6c6f"
  assert wire.encode_length_delimited(5, bytes.from_ints([0, 255])?)?.hex() == "2a0200ff"
}

test packed_and_unpacked_repeated {
  let packed = bytes.from_ints([50, 4, 1, 2, 172, 2])?
  let field = wire.decode_field(packed)?
  assert field.field.number == 6
  assert field.field.raw.hex() == packed.hex()
}

test enum_and_nested_match_go_goldens {
  assert wire.encode_varint_field(7, 0, 3)?.hex() == "3803"
  let inner = wire.encode_varint_field(1, 0, 42)?
  assert wire.encode_length_delimited(8, inner)?.hex() == "4202082a"
}

test negative_int32_is_ten_byte_varint {
  assert wire.encode_int32_field(1, -1)?.hex() == "08ffffffffffffffffff01"
  assert wire.encode_int32_field(1, -2)?.hex() == "08feffffffffffffffff01"
}

test varint_max_and_min_roundtrip {
  let max = wire.decode_varint(bytes.from_ints([255, 255, 255, 255, 255, 255, 255, 255, 255, 1])?)?
  assert max.hi == 4294967295 and max.lo == 4294967295 and max.size == 10
  assert wire.encode_varint(4294967295, 4294967295)?.hex() == "ffffffffffffffffff01"
  let top = wire.decode_varint(bytes.from_ints([255, 255, 255, 255, 255, 255, 255, 255, 127])?)?
  assert top.hi == 2147483647 and top.lo == 4294967295 and top.size == 9
  assert wire.encode_varint(2147483647, 4294967295)?.hex() == "ffffffffffffffff7f"
}

test varint_rejects_overlong_and_truncated {
  assert wire.decode_varint(bytes.from_ints([255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 1])?) is Err(_)
  assert wire.decode_varint(bytes.from_ints([255, 255, 255, 255, 255, 255, 255, 255, 255, 2])?) is Err(_)
  assert wire.decode_varint(bytes.from_ints([128])?) is Err(_)
  assert wire.decode_varint(b"") is Err(_)
}

test field_rejects_bad_wire_and_field_number {
  assert wire.decode_field(bytes.from_ints([11])?) is Err(_)
  assert wire.decode_field(bytes.from_ints([0])?) is Err(_)
  assert wire.decode_field(bytes.from_ints([124])?) is Err(_)
  assert wire.encode_tag(0, 0) is Err(_)
  assert wire.encode_tag(536870912, 0) is Err(_)
  assert wire.encode_tag(1, 3) is Err(_)
}

test float_roundtrips {
  for value in [1.0, 1.5, -1.5, 3.14159, 300.0, 1.0e20, 1.0e-10, 0.5] {
    let packed = wire.float_to_fixed64(value)?
    assert wire.fixed64_to_float(packed.hi, packed.lo)? == value
  }

  for value in [1.0, 1.5, -1.5, 300.0, 0.5, 2.0] {
    let bits32 = wire.float_to_fixed32(value)?
    assert wire.fixed32_to_float(bits32)? == value
  }

  let nan = wire.float_to_fixed64(0.0 / 0.0)?
  assert wire.fixed64_to_float(nan.hi, nan.lo)? != wire.fixed64_to_float(nan.hi, nan.lo)?
  let inf = wire.float_to_fixed64(1.0 / 0.0)?
  assert wire.fixed64_to_float(inf.hi, inf.lo)? > 1.0e308
  let sub = wire.float_to_fixed64(5.0e-324)?
  assert sub.hi == 0 and sub.lo == 1
}

test zigzag_roundtrips {
  for value in [-2147483648, -2, -1, 0, 1, 2, 2147483647] {
    let z = wire.zigzag32_encode(value)?
    assert wire.zigzag32(z.hi, z.lo)? == value
  }

  for value in [-9223372036854775807, -2, -1, 0, 1, 2, 9223372036854775807] {
    let z = wire.zigzag64_encode(value)?
    assert wire.zigzag64(z.hi, z.lo)? == value
  }

  assert wire.zigzag32_encode(2147483648) is Err(_)
}

test int64_bit_patterns {
  assert wire.varint_to_int64(4294967295, 4294967295)? == -1
  assert wire.varint_to_int64(2147483647, 4294967295)? == 9223372036854775807
  assert wire.varint_to_int64(2147483648, 0)? == -9223372036854775807 - 1
  assert wire.encode_int64_field(1, -2)?.hex() == "08feffffffffffffffff01"
}

test int64_negative_high_word {
  assert wire.encode_int64_field(1, -4294967296)?.hex() == "0880808080f0ffffffff01"
  assert wire.encode_int64_field(1, -4294967297)?.hex() == "08ffffffffefffffffff01"
  assert wire.encode_int64_field(1, -9223372036854775807 - 1)?.hex() == "0880808080808080808001"
}
