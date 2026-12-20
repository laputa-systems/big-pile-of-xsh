use decode
use interp
use validate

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

pure instantiate_bytes(data: Bytes) -> interp.Instance {
  match decode.decode(data) {
    Ok(m) => {
      match interp.instantiate(m) {
        Ok(inst) => inst
        else => {
          assert false
          {module: m, memory: []}
        }
      }
    }
    else => {
      assert false
      {module: {types: [], func_types: [], memories: [], exports: [], bodies: []}, memory: []}
    }
  }
}

pure first_i32(r: interp.CallResult) -> Int {
  match r.values[0] {
    interp.I32(v) => v
    else => -999999
  }
}

test add_two_three { |ctx|
  let inst = instantiate_bytes(add_bytes())
  let r = interp.call(inst, "add", [interp.I32(2), interp.I32(3)], 1000)
  assert r.trap == null
  assert first_i32(r) == 5
}

test add_wrap { |ctx|
  let inst = instantiate_bytes(add_bytes())
  let r = interp.call(inst, "add", [interp.I32(2147483647), interp.I32(1)], 1000)
  assert r.trap == null
  assert first_i32(r) == -2147483648
}

test add_negative { |ctx|
  let inst = instantiate_bytes(add_bytes())
  let r = interp.call(inst, "add", [interp.I32(-5), interp.I32(3)], 1000)
  assert r.trap == null
  assert first_i32(r) == -2
}

test sum_to_five { |ctx|
  let inst = instantiate_bytes(sum_bytes())
  let r = interp.call(inst, "sum_to", [interp.I32(5)], 10000)
  assert r.trap == null
  assert first_i32(r) == 10
}

test sum_to_zero { |ctx|
  let inst = instantiate_bytes(sum_bytes())
  let r = interp.call(inst, "sum_to", [interp.I32(0)], 10000)
  assert r.trap == null
  assert first_i32(r) == 0
}

test sum_to_one { |ctx|
  let inst = instantiate_bytes(sum_bytes())
  let r = interp.call(inst, "sum_to", [interp.I32(1)], 10000)
  assert r.trap == null
  assert first_i32(r) == 0
}

test mem_roundtrip { |ctx|
  let inst = instantiate_bytes(mem_bytes())
  let r = interp.call(inst, "mem", [], 1000)
  assert r.trap == null
  assert first_i32(r) == 42
}

test div_trap_zero { |ctx|
  let inst = instantiate_bytes(div_bytes())
  let r = interp.call(inst, "div", [interp.I32(10), interp.I32(0)], 1000)
  assert r.trap != null
  match r.trap ?? interp.Unreachable {
    interp.IntegerDivideByZero => assert true
    else => assert false
  }
}

test div_ok { |ctx|
  let inst = instantiate_bytes(div_bytes())
  let r = interp.call(inst, "div", [interp.I32(10), interp.I32(3)], 1000)
  assert r.trap == null
  assert first_i32(r) == 3
}

test div_neg { |ctx|
  let inst = instantiate_bytes(div_bytes())
  let r = interp.call(inst, "div", [interp.I32(-7), interp.I32(2)], 1000)
  assert r.trap == null
  assert first_i32(r) == -3
}

test spin_fuel_exhausted { |ctx|
  let inst = instantiate_bytes(spin_bytes())
  let r = interp.call(inst, "spin", [], 100)
  assert r.trap != null
  match r.trap ?? interp.Unreachable {
    interp.FuelExhausted => assert true
    else => assert false
  }
}

test bad_export { |ctx|
  let inst = instantiate_bytes(add_bytes())
  let r = interp.call(inst, "nope", [], 100)
  assert r.trap != null
  match r.trap ?? interp.Unreachable {
    interp.BadExport(_) => assert true
    else => assert false
  }
}

test validate_add { |ctx|
  match decode.decode(add_bytes()) {
    Ok(m) => {
      match validate.validate_module(m) {
        Ok(_) => assert true
        else => assert false
      }
    }
    else => assert false
  }
}

test validate_sum { |ctx|
  match decode.decode(sum_bytes()) {
    Ok(m) => {
      match validate.validate_module(m) {
        Ok(_) => assert true
        else => assert false
      }
    }
    else => assert false
  }
}

test validate_mem { |ctx|
  match decode.decode(mem_bytes()) {
    Ok(m) => {
      match validate.validate_module(m) {
        Ok(_) => assert true
        else => assert false
      }
    }
    else => assert false
  }
}

test validate_div { |ctx|
  match decode.decode(div_bytes()) {
    Ok(m) => {
      match validate.validate_module(m) {
        Ok(_) => assert true
        else => assert false
      }
    }
    else => assert false
  }
}

test validate_spin { |ctx|
  match decode.decode(spin_bytes()) {
    Ok(m) => {
      match validate.validate_module(m) {
        Ok(_) => assert true
        else => assert false
      }
    }
    else => assert false
  }
}
