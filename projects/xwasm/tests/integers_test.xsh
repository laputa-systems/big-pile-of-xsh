use decode
use encode
use interp
use validate

test wabt_integer_boundaries { |ctx|
  let cases = [
    {file: p"fixtures/integers.wasm", count: 17},
    {file: p"fixtures/words.wasm", count: 9},
  ]
  for item in cases {
    let data = (ctx.core_dir / item.file).read_bytes()?
    if let Ok(m) = decode.decode(data) {
      let expected: Result[Bytes, encode.EncodeError] = Ok(data)
      assert encode.encode(m) == expected
      assert validate.validate_module(m) is Ok(_)
      if let Ok(instance) = interp.instantiate(m) {
        assert m.exports.len() == item.count
        for entry in m.exports {
          let result = interp.call(instance, entry.name, [], 100)
          assert result.trap == null, entry.name
          assert result.values == [interp.I32(1)], entry.name
        }
      } else {
        test.fail("WABT integer fixture did not instantiate")
      }
    } else {
      test.fail("WABT integer fixture did not decode")
    }
  }
}

test wabt_float_constants_preserve_raw_bits { |ctx|
  let data = (ctx.core_dir / p"fixtures/float_bits.wasm").read_bytes()?
  if let Ok(m) = decode.decode(data) {
    let expected: Result[Bytes, encode.EncodeError] = Ok(data)
    assert encode.encode(m) == expected
  } else {
    test.fail("WABT float fixture did not decode")
  }
}
