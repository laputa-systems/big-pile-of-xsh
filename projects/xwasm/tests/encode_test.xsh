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
  match decode.decode(data) {
    Ok(m) => {
      match encode.encode(m) {
        Ok(out) => out == data
        else => false
      }
    }
    else => false
  }
}

test roundtrip_add { |ctx| assert roundtrip(add_bytes()) }

test roundtrip_sum { |ctx| assert roundtrip(sum_bytes()) }

test roundtrip_mem { |ctx| assert roundtrip(mem_bytes()) }

test roundtrip_div { |ctx| assert roundtrip(div_bytes()) }

test roundtrip_spin { |ctx| assert roundtrip(spin_bytes()) }

test encode_empty_module_rejects { |ctx|
  match decode.decode(bytes.from_ints([0, 97, 115, 109, 1, 0, 0, 0])?) {
    Ok(m) => {
      assert m.types.len() == 0
      assert m.bodies.len() == 0
    }
    else => assert false
  }
}
