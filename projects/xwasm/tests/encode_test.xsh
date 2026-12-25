use decode
use encode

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

pure div_bytes() -> Bytes {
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
      100,
      105,
      118,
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
      109,
      11,
    ],
  )?
}

pure spin_bytes() -> Bytes {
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
      4,
      1,
      96,
      0,
      0,
      3,
      2,
      1,
      0,
      7,
      8,
      1,
      4,
      115,
      112,
      105,
      110,
      0,
      0,
      10,
      9,
      1,
      7,
      0,
      3,
      64,
      12,
      0,
      11,
      11,
    ],
  )?
}

pure roundtrip(data: Bytes) -> Bool {
  if let Ok(m) = decode.decode(data) {
    if let Ok(out) = encode.encode(m) {
      out == data
    } else {
      false
    }
  } else {
    false
  }
}

test roundtrip_add { assert roundtrip(add_bytes()) }

test roundtrip_sum { assert roundtrip(sum_bytes()) }

test roundtrip_mem { assert roundtrip(mem_bytes()) }

test roundtrip_div { assert roundtrip(div_bytes()) }

test roundtrip_spin { assert roundtrip(spin_bytes()) }

test encode_empty_module_rejects {
  if let Ok(m) = decode.decode(bytes.from_ints([0, 97, 115, 109, 1, 0, 0, 0])?) {
    assert m.types.is_empty()
    assert m.bodies.is_empty()
  } else {
    assert false
  }
}

test custom_sections_keep_their_places {
  # Around an empty type section comes one name twice; the last section follows the data.
  let head = b"\0asm\x01\0\0\0"
  let one = b"\0\x03\x01a1"
  let two = b"\0\x03\x01a2"
  let memory = b"\x05\x03\x01\0\x01"
  let data = b"\x0b\x07\x01\0A\0\x0b\x01x"
  let last = b"\0\x06\x05\xc3\xa9tat"
  let raw = bytes.concat([head, one, two, memory, two, data, last])
  guard let module = decode.decode(raw) else { fail "the module is not read" }
  assert [custom.after for custom in module.customs] == [0, 0, 5, 11]
  assert module.customs[3].name == "état" and module.customs[3].content.is_empty()
  guard let copy = encode.encode(module) else { fail "the module is not written" }
  assert copy == raw
  assert decode.decode(bytes.concat([head, b"\0\x01\x02ab"])) is Err(_)
}
