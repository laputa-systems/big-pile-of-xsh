use decode
use validate

test valid_memory_maximum_65536 { |ctx|
  let data = (ctx.core_dir / p"fixtures/memory.6.wasm").read_bytes()?
  if let Ok(m) = decode.decode(data) {
    assert validate.validate_module(m) is Ok(_)
  } else {
    test.fail("valid reference module failed to decode")
  }
}

test invalid_memory_maximum_65537 { |ctx|
  let data = (ctx.core_dir / p"fixtures/memory.23.wasm").read_bytes()?
  if let Ok(m) = decode.decode(data) {
    assert validate.validate_module(m) is Err(.BadMemoryLimit)
  } else {
    test.fail("invalid maximum must reach validation")
  }
}
