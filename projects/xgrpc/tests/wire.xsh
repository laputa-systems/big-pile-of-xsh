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

test unsigned_words_preserve_all_bits_and_reject_overflow {
  let max = 4294967295
  let raw = wire.encode_fixed64_bytes(max, max)?
  assert raw.hex() == "ffffffffffffffff"
  let encoded = wire.encode_fixed64(1, max, max)?
  let field = wire.decode_field(encoded)?
  assert field.field.wire == wire.Fixed64(max, max)
  assert wire.encode_fixed32_bytes(max + 1) is Err(.Overflow)
  assert wire.encode_fixed32_bytes(-256) is Err(.Overflow)
  assert wire.encode_fixed64_bytes(max + 1, 0) is Err(.Overflow)
  assert wire.encode_fixed64_bytes(0, max + 1) is Err(.Overflow)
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

test float64_finite_extremes_match_go_oracle {
  let max = wire.float_to_fixed64(1.7976931348623157e308)?
  assert max.hi == 2146435071 and max.lo == 4294967295
  let big = wire.float_to_fixed64(1.5e308)?
  assert big.hi == 2146087789 and big.lo == 1222749424
  let neg_big = wire.float_to_fixed64(-1.5e308)?
  assert neg_big.hi == 4293571437 and neg_big.lo == 1222749424
  let neg_max = wire.float_to_fixed64(-1.7976931348623157e308)?
  assert neg_max.hi == 4293918719 and neg_max.lo == 4294967295
  let near_power = wire.float_to_fixed64(1023.9999999999999)?
  assert near_power.hi == 1083179007 and near_power.lo == 4294967295
  assert wire.fixed64_to_float(max.hi, max.lo)? == 1.7976931348623157e308
  assert wire.fixed64_to_float(big.hi, big.lo)? == 1.5e308
  assert wire.fixed64_to_float(neg_big.hi, neg_big.lo)? == -1.5e308
  assert wire.fixed64_to_float(neg_max.hi, neg_max.lo)? == -1.7976931348623157e308
  assert wire.fixed64_to_float(near_power.hi, near_power.lo)? == 1023.9999999999999
}

test float32_boundaries_and_rounding_match_go_oracle {
  assert wire.float_to_fixed32(3.4028234663852886e38)? == 2139095039
  assert wire.float_to_fixed32(3.40282355e38)? == 2139095039
  assert wire.float_to_fixed32(3.4028235677973366e38)? == 2139095040
  assert wire.float_to_fixed32(-3.4028234663852886e38)? == 4286578687
  assert wire.float_to_fixed32(-3.40282355e38)? == 4286578687
  assert wire.float_to_fixed32(-3.4028235677973366e38)? == 4286578688
  assert wire.float_to_fixed32(1.000000059604644775390625)? == 1065353216
  assert wire.float_to_fixed32(-1.000000059604644775390625)? == 3212836864
  assert wire.float_to_fixed32(1.000000178813934326171875)? == 1065353218
  assert wire.float_to_fixed32(7.006492321624085e-46)? == 0
  assert wire.float_to_fixed32(-7.006492321624085e-46)? == 2147483648
  assert wire.float_to_fixed32(2.1019476964872256e-45)? == 2
  assert wire.float_to_fixed32(1.1754943508222875e-38)? == 8388608
  assert wire.float_to_fixed32(1.1754942106924411e-38)? == 8388607
  assert wire.float_to_fixed32(1.401298464324817e-45)? == 1
  assert wire.fixed32_to_float(1065353216)? == 1.0
  assert wire.fixed32_to_float(2139095039)? == 3.4028234663852886e38
}

test float_special_bit_patterns {
  let payload64 = wire.fixed64_to_float(4294443008, 1)?
  let payload32 = wire.fixed32_to_float(4290772993)?
  assert wire.encode_float64(1, payload64)?.hex() == "09000000000000f87f"
  assert wire.encode_float32(2, payload32)?.hex() == "150000c07f"
  let nan64 = wire.float_to_fixed64(0.0 / 0.0)?
  assert nan64.hi == 2146959360 and nan64.lo == 0
  let inf64 = wire.float_to_fixed64(1.0 / 0.0)?
  assert inf64.hi == 2146435072 and inf64.lo == 0
  let ninf64 = wire.float_to_fixed64(-1.0 / 0.0)?
  assert ninf64.hi == 4293918720 and ninf64.lo == 0
  let negzero64 = wire.float_to_fixed64(-0.0)?
  assert negzero64.hi == 2147483648 and negzero64.lo == 0
  assert wire.float_to_fixed32(0.0 / 0.0)? == 2143289344
  assert wire.float_to_fixed32(1.0 / 0.0)? == 2139095040
  assert wire.float_to_fixed32(-1.0 / 0.0)? == 4286578688
  assert wire.float_to_fixed32(-0.0)? == 2147483648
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

test full_width_values_and_tags_match_go {
  let max = 4294967295
  assert wire.encode_uint64_field(1, 1, 0)?.hex() == "088080808010"
  assert wire.encode_uint64_field(1, 2147483648, 0)?.hex() == "0880808080808080808001"
  assert wire.encode_uint64_field(1, max, max)?.hex() == "08ffffffffffffffffff01"
  let oversized = bytes.from_ints([128, 128, 128, 128, 128, 1, 1])?
  assert wire.decode_field(oversized) is Err(.BadFieldNumber {..})
  assert wire.zigzag32(0, -1) is Err(.Overflow)
  assert wire.varint_to_int32(0, -1) is Err(.Overflow)
}

test tags_above_five_bytes_are_rejected {
  let five = bytes.from_ints([136, 128, 128, 128, 0, 1])?
  let six = bytes.from_ints([136, 128, 128, 128, 128, 0, 1])?
  assert wire.decode_field(five) is Ok(_)
  assert wire.decode_field(six) is Err(.TooLong {..})
}
