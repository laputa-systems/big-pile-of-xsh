use src.pg

cli main(copies: Int) [error] {
  fail "expected 1, 8 or 128 copies" unless copies in [1, 8, 128]
  let samples = [-2147483648, -65537, -32768, -1, 0, 32767, 65536, 2147483647]
  var i = 0
  while i < copies * 64 {
    let raw = pg.i32_signed_bytes(samples[i % samples.len()])?
    let half = pg.be16_signed_at(raw, 2)?
    let full = pg.be32_signed_at(raw, 0)?
    print f"{raw.hex()} {half} {full}"
    i += 1
  }
}
