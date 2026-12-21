use xgrpc.wire

cli main(copies: Int) [error] {
  fail "expected 1, 8 or 128 copies" unless copies in [1, 8, 128]
  let samples = [0.0, -0.0, 5e-324, -2.2250738585072014e-308, 1.5, -1.25, 1.7976931348623157e308, -1.5e308]
  var i = 0
  while i < copies * 64 {
    let a = wire.encode_float64(1, samples[i % samples.len()])?
    let b = wire.encode_float32(2, (i - 256).float() / 8.0)?
    print bytes.concat([a, b]).hex()
    i += 1
  }
}
