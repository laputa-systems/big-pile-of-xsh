use src.codec as xcodec
use src.fb
use src.types

test int32_roundtrip {
  let b = xcodec.pack_int32_le(-123456)?
  let v = xcodec.unpack_int32_le(b, 0)?
  assert v == -123456
}

test int32_negative_one {
  let b = xcodec.pack_int32_le(-1)?
  assert b.hex() == "ffffffff"
  let v = xcodec.unpack_int32_le(b, 0)?
  assert v == -1
}

test int32_out_of_range {
  let r = xcodec.pack_int32_le(2147483648)
  assert r is Err(_)
}

test int64_min {
  let b = xcodec.pack_int64_le(-9223372036854775807 - 1)?
  let v = xcodec.unpack_int64_le(b, 0)?
  assert v == -9223372036854775807 - 1
  assert b.hex() == "0000000000000080"
}

test int64_max {
  let b = xcodec.pack_int64_le(9223372036854775807)?
  assert b.hex() == "ffffffffffffff7f"
  let v = xcodec.unpack_int64_le(b, 0)?
  assert v == 9223372036854775807
}

test u32_roundtrip {
  let b = xcodec.pack_u32_le(4294967295)?
  assert b.hex() == "ffffffff"
  let v = xcodec.unpack_u32_le(b, 0)?
  assert v == 4294967295
}

test unsigned_field_limits {
  assert xcodec.pack_u16_le(65535)? == b"\xff\xff"
  assert xcodec.pack_u16_le(65536) is Err(_)
  assert xcodec.pack_u32_le(4294967296) is Err(_)
  assert xcodec.pack_u32_le(-1) is Err(_)
  assert xcodec.unpack_u16_le(b"\0\xff\xff", 1)? == 65535
  assert xcodec.unpack_u16_le(b"\0\0", -1) is Err(_)
  assert xcodec.unpack_u32_le(b"", 9223372036854775807) is Err(_)
}

test float64_known_vectors {
  let b15 = xcodec.pack_float64_le(1.5)?
  assert b15.hex() == "000000000000f83f"
  let v15 = xcodec.unpack_float64_le(b15, 0)?
  assert v15 == 1.5
  let b1 = xcodec.pack_float64_le(1.0)?
  assert b1.hex() == "000000000000f03f"
  let v1 = xcodec.unpack_float64_le(b1, 0)?
  assert v1 == 1.0
  let bneg = xcodec.pack_float64_le(-1.5)?
  assert bneg.hex() == "000000000000f8bf"
  let vneg = xcodec.unpack_float64_le(bneg, 0)?
  assert vneg == -1.5
  let bz = xcodec.pack_float64_le(0.0)?
  assert bz.hex() == "0000000000000000"
  let bnz = xcodec.pack_float64_le(-0.0)?
  assert bnz.hex() == "0000000000000080"
  let vz = xcodec.unpack_float64_le(bnz, 0)?
  let inv = 1.0 / vz
  assert inv < 0.0
}

test float64_inf_nan {
  let bp = xcodec.pack_float64_le(1.0 / 0.0)?
  assert bp.hex() == "000000000000f07f"
  let bn = xcodec.pack_float64_le(-1.0 / 0.0)?
  assert bn.hex() == "000000000000f0ff"
  let bnan = xcodec.pack_float64_le(0.0 / 0.0)?
  assert bnan.hex() == "000000000000f87f"
  let vn = xcodec.unpack_float64_le(bnan, 0)?
  assert vn != vn
  let vp = xcodec.unpack_float64_le(bp, 0)?
  assert vp > 1.7976931348623157e308
}

test float64_subnormal_and_half {
  let b = xcodec.pack_float64_le(0.5)?
  assert b.hex() == "000000000000e03f"
  let v = xcodec.unpack_float64_le(b, 0)?
  assert v == 0.5
  let third = xcodec.pack_float64_le(1.0 / 3.0)?
  let v3 = xcodec.unpack_float64_le(third, 0)?
  let diff = v3 - 1.0 / 3.0
  assert diff.abs() < 0.000000000000001
}

test validity_roundtrip {
  let bm = xcodec.encode_validity_bitmap([true, false, true, true, false, false, false, true, true])?
  assert bm.hex() == "8d01"
  let decoded = xcodec.decode_validity_bitmap(bm, 9)?
  assert decoded == [true, false, true, true, false, false, false, true, true]
}

test validity_empty {
  let bm = xcodec.encode_validity_bitmap([])?
  assert bm.is_empty()
  let decoded = xcodec.decode_validity_bitmap(bm, 0)?
  assert decoded.is_empty()
}

test validity_truncated {
  let bm = bytes.from_ints([0])?
  let r = xcodec.decode_validity_bitmap(bm, 16)
  assert r is Err(_)
}

test signed_bytes_across_negative_boundaries {
  assert xcodec.pack_int32_le(-5)?.hex() == "fbffffff"
  assert xcodec.pack_int32_le(5)?.hex() == "05000000"
  assert xcodec.pack_int32_le(-256)?.hex() == "00ffffff"
  assert xcodec.pack_int32_le(-257)?.hex() == "fffeffff"
}

test pack_u16_i16 {
  let b = xcodec.pack_u16_le(258)?
  assert b.hex() == "0201"
  let v = xcodec.unpack_u16_le(b, 0)?
  assert v == 258
  let s = xcodec.pack_i16_le(-2)?
  assert s.hex() == "feff"
  let sv = xcodec.unpack_i16_le(s, 0)?
  assert sv == -2
}

test unpack_offset_out_of_range_errors {
  let b = bytes.pack_le(16909060, 4)?
  let r = bytes.unpack_le(b, 4, offset: 1)
  assert r is Err(_)
  let r2 = bytes.unpack_le(b, 8)
  assert r2 is Err(_)
}

test int32_boundary_bytes {
  let lo = xcodec.pack_int32_le(-2147483648)?
  assert lo.hex() == "00000080"
  let hi = xcodec.pack_int32_le(2147483647)?
  assert hi.hex() == "ffffff7f"
  assert xcodec.unpack_int32_le(lo, 0)? == -2147483648
  assert xcodec.unpack_int32_le(hi, 0)? == 2147483647
}

test unpack_int64_at_offset {
  let b = bytes.concat([xcodec.pack_int64_le(111)?, xcodec.pack_int64_le(-222)?])
  assert xcodec.unpack_int64_le(b, 0)? == 111
  assert xcodec.unpack_int64_le(b, 8)? == -222
}

test float64_extreme_magnitudes {
  let b = xcodec.pack_float64_le(1e308)?
  assert b.hex() == "a0c8eb85f3cce17f"
  let v = xcodec.unpack_float64_le(b, 0)?
  assert v == 1e308
  let nb = xcodec.pack_float64_le(-1e308)?
  assert nb.hex() == "a0c8eb85f3cce1ff"
  assert xcodec.unpack_float64_le(nb, 0)? == -1e308
}

test buffer_widths_and_signed_metadata {
  assert xcodec.validity_byte_count(9) == 2
  assert xcodec.utf8_byte_count("é")? == 2
  assert xcodec.utf8_bytes("é")?.hex() == "c3a9"
  assert fb.fb_read_i8(bytes.from_ints([128])?, 0)? == -128
  assert fb.fb_read_i8(b"", 0) is Err(_)
}

test nullable_int32_sum {
  let schema = types.make_schema([types.make_field("v", .Int32, true)])
  assert schema.fields[0].nullable
  assert types.sum_int32([2147483647, null, 1])? == 2147483648
}

test float64_signed_bits {
  assert xcodec.float_to_bits_i64(-0.0)? == -9223372036854775807 - 1
  assert xcodec.float_to_bits_i64(0.0 / 0.0)? == 9221120237041090560
  assert xcodec.float_to_bits_i64(-1.0 / 0.0)? == -4503599627370496
}
