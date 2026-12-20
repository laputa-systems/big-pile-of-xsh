use decode
use validate

pure memory_limit(max_low: Int) -> Bytes {
  bytes.from_ints([0, 97, 115, 109, 1, 0, 0, 0, 5, 6, 1, 1, 0, max_low, 128, 4])?
}

test valid_memory_maximum_65536 {
  if let Ok(m) = decode.decode(memory_limit(128)) {
    match validate.validate_module(m) {
      Ok(_) => assert true
      else => assert false
    }
  } else {
    assert false
  }
}

test invalid_memory_maximum_65537 {
  if let Ok(m) = decode.decode(memory_limit(129)) {
    match validate.validate_module(m) {
      Err(.BadMemoryLimit) => assert true
      else => assert false
    }
  } else {
    assert false
  }
}
