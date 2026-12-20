use src.codec as xcodec

test float64_subnormal_min {
  let b = xcodec.pack_float64_le(5e-324)?
  assert b.hex() == "0100000000000000"
  let v = xcodec.unpack_float64_le(b, 0)?
  let ratio = v / 5e-324
  assert ratio == 1.0
}

test float64_smallest_normal {
  let b = xcodec.pack_float64_le(2.2250738585072014e-308)?
  assert b.hex() == "0000000000001000"
  let v = xcodec.unpack_float64_le(b, 0)?
  assert v == 2.2250738585072014e-308
}

test float64_decimal {
  let b = xcodec.pack_float64_le(0.1)?
  assert b.hex() == "9a9999999999b93f"
  let v = xcodec.unpack_float64_le(b, 0)?
  assert v == 0.1
}

test float64_negative_values {
  let b = xcodec.pack_float64_le(-2.5)?
  assert b.hex() == "00000000000004c0"
  let v = xcodec.unpack_float64_le(b, 0)?
  assert v == -2.5
  let c = xcodec.pack_float64_le(-123.456)?
  let w = xcodec.unpack_float64_le(c, 0)?
  assert w == -123.456
}

test float64_roundtrip_various {
  let vals = [0.0, 1.0, -1.0, 2.5, -2.5, 100.0, -100.0, 0.5, -0.5, 3.141592653589793, 1e10, -1e10]
  for val in vals {
    let b = xcodec.pack_float64_le(val)?
    let back = xcodec.unpack_float64_le(b, 0)?
    assert back == val
  }
}

test float64_large_roundtrip {
  let b = xcodec.pack_float64_le(123456.789)?
  assert b.hex() == "c976be9f0c24fe40"
  let v = xcodec.unpack_float64_le(b, 0)?
  assert v == 123456.789
}

test binary64_reads_respect_offset_and_bounds {
  let data = bytes.from_ints([9, 255, 255, 255, 255, 255, 255, 239, 127])?
  assert xcodec.unpack_float64_le(data, 1)? == 1.7976931348623157e308
  assert xcodec.unpack_float64_le(data, -1) is Err(_)
  assert xcodec.unpack_float64_le(data, 2) is Err(_)
  assert xcodec.bits_to_float_i64(4503599627370495)? == 2.225073858507201e-308
  assert xcodec.bits_to_float_i64(-4503599627370496)? == -1.0 / 0.0
  let negative_zero = xcodec.bits_to_float_i64(-9223372036854775807 - 1)?
  assert 1.0 / negative_zero < 0.0
}

test binary64_exponent_sweep {
  for sign in [0, 1] {
    let high = if sign == 0 { 0 } else { -9223372036854775807 - 1 }
    var exponent = 0
    while exponent <= 2047 {
      for fraction in [0, 1, 4503599627370495] {
        let bits = high + exponent * 4503599627370496 + fraction
        let actual = xcodec.bits_to_float_i64(bits)?
        if exponent == 2047 and fraction != 0 {
          assert actual != actual
        } else {
          var magnitude = 0.0
          if exponent == 2047 {
            magnitude = 1.0 / 0.0
          } else if exponent == 0 {
            magnitude = fraction.float() * 5e-324
          } else {
            let mantissa = 1.0 + fraction.float() / 4503599627370496.0
            magnitude = mantissa * 2.0.pow((exponent - 1023).float())
          }

          let expected = if sign == 0 { magnitude } else { -magnitude }
          assert actual == expected
          if magnitude == 0.0 {
            assert 1.0 / actual == 1.0 / expected
          }
        }
      }

      exponent += 1
    }
  }
}
