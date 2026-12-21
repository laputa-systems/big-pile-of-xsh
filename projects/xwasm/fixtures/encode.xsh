use decode
use encode

cli main(copies: Int) [fs, error] {
  fail "expected 1, 8 or 128 copies" unless copies in [1, 8, 128]
  let raw = p"fixtures/integers.wasm".read_bytes()?
  if let Ok(m) = decode.decode(raw) {
    for _ in range(copies) {
      if let Ok(data) = encode.encode(m) {
        assert data == raw
        print data.hex()
      } else {
        fail "could not encode the WABT module"
      }
    }
  } else {
    fail "could not decode the WABT module"
  }
}
