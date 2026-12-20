use decode

## Hand-assembled fixtures (see fixtures/*.wasm for the same bytes).
pure add_bytes() -> Bytes {
  bytes.from_ints(
    [
      0,
      97,
      115,
      109,
      1,
      0,
      0,
      0,
      1,
      7,
      1,
      96,
      2,
      127,
      127,
      1,
      127,
      3,
      2,
      1,
      0,
      7,
      7,
      1,
      3,
      97,
      100,
      100,
      0,
      0,
      10,
      9,
      1,
      7,
      0,
      32,
      0,
      32,
      1,
      106,
      11,
    ],
  )?
}

pure sum_bytes() -> Bytes {
  bytes.from_ints(
    [
      0,
      97,
      115,
      109,
      1,
      0,
      0,
      0,
      1,
      6,
      1,
      96,
      1,
      127,
      1,
      127,
      3,
      2,
      1,
      0,
      7,
      10,
      1,
      6,
      115,
      117,
      109,
      95,
      116,
      111,
      0,
      0,
      10,
      45,
      1,
      43,
      1,
      2,
      127,
      65,
      0,
      33,
      1,
      65,
      0,
      33,
      2,
      2,
      64,
      3,
      64,
      32,
      1,
      32,
      0,
      78,
      13,
      1,
      32,
      2,
      32,
      1,
      106,
      33,
      2,
      32,
      1,
      65,
      1,
      106,
      33,
      1,
      12,
      0,
      11,
      11,
      32,
      2,
      11,
    ],
  )?
}

pure mem_bytes() -> Bytes {
  bytes.from_ints(
    [
      0,
      97,
      115,
      109,
      1,
      0,
      0,
      0,
      1,
      5,
      1,
      96,
      0,
      1,
      127,
      3,
      2,
      1,
      0,
      5,
      3,
      1,
      0,
      1,
      7,
      7,
      1,
      3,
      109,
      101,
      109,
      0,
      0,
      10,
      16,
      1,
      14,
      0,
      65,
      0,
      65,
      42,
      54,
      2,
      0,
      65,
      0,
      40,
      2,
      0,
      11,
    ],
  )?
}

test decode_add_header { |ctx|
  match decode.decode(add_bytes()) {
    Ok(m) => {
      assert m.types.len() == 1
      assert m.func_types.len() == 1
      assert m.exports.len() == 1
      assert m.bodies.len() == 1
    }
    else => assert false
  }
}

test decode_add_type { |ctx|
  match decode.decode(add_bytes()) {
    Ok(m) => {
      assert m.types[0].params.len() == 2
      assert m.types[0].results.len() == 1
    }
    else => assert false
  }
}

test decode_add_export { |ctx|
  match decode.decode(add_bytes()) {
    Ok(m) => {
      assert m.exports[0].name == "add"
      assert m.exports[0].index == 0
    }
    else => assert false
  }
}

test decode_add_body { |ctx|
  match decode.decode(add_bytes()) {
    Ok(m) => {
      assert m.bodies[0].instrs.len() == 4
      assert m.bodies[0].locals.len() == 0
    }
    else => assert false
  }
}

test decode_sum_body { |ctx|
  match decode.decode(sum_bytes()) {
    Ok(m) => {
      assert m.bodies[0].locals.len() == 2
      assert m.bodies[0].instrs.len() > 10
    }
    else => assert false
  }
}

test decode_mem_section { |ctx|
  match decode.decode(mem_bytes()) {
    Ok(m) => {
      assert m.memories.len() == 1
      assert m.memories[0].min == 1
      assert m.memories[0].flags == 0
    }
    else => assert false
  }
}

test decode_bad_magic { |ctx|
  match decode.decode(bytes.from_text("not a wasm module at all")) {
    Ok(_) => assert false
    else => assert true
  }
}

test decode_empty { |ctx|
  match decode.decode(bytes.from_ints([])?) {
    Ok(_) => assert false
    else => assert true
  }
}

test decode_truncated { |ctx|
  match decode.decode(bytes.from_ints([0, 97, 115, 109, 1, 0, 0, 0, 1, 7, 1])?) {
    Ok(_) => assert false
    else => assert true
  }
}

test decode_bad_version { |ctx|
  match decode.decode(bytes.from_ints([0, 97, 115, 109, 2, 0, 0, 0])?) {
    Ok(_) => assert false
    else => assert true
  }
}

test decode_unknown_section { |ctx|
  match decode.decode(bytes.from_ints([0, 97, 115, 109, 1, 0, 0, 0, 99, 1, 0])?) {
    Ok(_) => assert false
    else => assert true
  }
}

test decode_out_of_order { |ctx|
  match decode.decode(bytes.from_ints([0, 97, 115, 109, 1, 0, 0, 0, 3, 1, 0, 1, 1, 0])?) {
    Ok(_) => assert false
    else => assert true
  }
}

test decode_duplicate_section { |ctx|
  match decode.decode(bytes.from_ints([0, 97, 115, 109, 1, 0, 0, 0, 1, 1, 0, 1, 1, 0])?) {
    Ok(_) => assert false
    else => assert true
  }
}
