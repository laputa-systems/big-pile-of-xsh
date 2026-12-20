use src.codec as xcodec

cli main(copies: Int) [error] {
  fail "expected 1, 8 or 128 copies" unless copies in [1, 8, 128]
  let floats = [
    0.0,
    -0.0,
    5e-324,
    -2.2250738585072014e-308,
    1.5,
    -1.25,
    1.7976931348623157e308,
    -1.5e308,
  ]
  var index = 0
  while index < copies * 64 {
    let integer = xcodec.pack_int64_le(index - 256)?
    let real = xcodec.pack_float64_le(floats[index % floats.len()])?
    print bytes.concat([integer, real]).hex()
    index += 1
  }
}
