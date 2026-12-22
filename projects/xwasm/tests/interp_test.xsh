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
  if let Ok(m) = decode.decode(data) {
    if let Ok(inst) = interp.instantiate(m) {
      inst
    } else {
      assert false
      interp.Instance(module: m, memory: interp.empty_memory(0))
    }
  } else {
    assert false
    interp.Instance(
      module: decode.WasmModule(types: [], func_types: [], memories: [], exports: [], bodies: []),
      memory: interp.empty_memory(0),
    )
  }
}

pure first_i32(r: interp.CallResult) -> Int {
  if let .I32(v) = r.values[0] {
    v
  } else {
    -999999
  }
}

test add_two_three {
  let inst = instantiate_bytes(add_bytes())
  let r = interp.call(inst, "add", [.I32(2), .I32(3)], 1000)
  assert r.trap == null
  assert first_i32(r) == 5
}

test add_wrap {
  let inst = instantiate_bytes(add_bytes())
  let r = interp.call(inst, "add", [.I32(2147483647), .I32(1)], 1000)
  assert r.trap == null
  assert first_i32(r) == -2147483648
}

test add_negative {
  let inst = instantiate_bytes(add_bytes())
  let r = interp.call(inst, "add", [.I32(-5), .I32(3)], 1000)
  assert r.trap == null
  assert first_i32(r) == -2
}

test sum_to_five {
  let inst = instantiate_bytes(sum_bytes())
  let r = interp.call(inst, "sum_to", [.I32(5)], 10000)
  assert r.trap == null
  assert first_i32(r) == 10
}

test sum_to_zero {
  let inst = instantiate_bytes(sum_bytes())
  let r = interp.call(inst, "sum_to", [.I32(0)], 10000)
  assert r.trap == null
  assert first_i32(r) == 0
}

test sum_to_one {
  let inst = instantiate_bytes(sum_bytes())
  let r = interp.call(inst, "sum_to", [.I32(1)], 10000)
  assert r.trap == null
  assert first_i32(r) == 0
}

test mem_roundtrip {
  let inst = instantiate_bytes(mem_bytes())
  let r = interp.call(inst, "mem", [], 1000)
  assert r.trap == null
  assert first_i32(r) == 42
}

test div_trap_zero {
  let inst = instantiate_bytes(div_bytes())
  let r = interp.call(inst, "div", [.I32(10), .I32(0)], 1000)
  assert r.trap != null
  match r.trap ?? .Unreachable {
    interp.IntegerDivideByZero => assert true
    else => assert false
  }
}

test div_ok {
  let inst = instantiate_bytes(div_bytes())
  let r = interp.call(inst, "div", [.I32(10), .I32(3)], 1000)
  assert r.trap == null
  assert first_i32(r) == 3
}

test div_neg {
  let inst = instantiate_bytes(div_bytes())
  let r = interp.call(inst, "div", [.I32(-7), .I32(2)], 1000)
  assert r.trap == null
  assert first_i32(r) == -3
}

test spin_fuel_exhausted {
  let inst = instantiate_bytes(spin_bytes())
  let r = interp.call(inst, "spin", [], 100)
  assert r.trap != null
  match r.trap ?? .Unreachable {
    interp.FuelExhausted => assert true
    else => assert false
  }
}

test bad_export {
  let inst = instantiate_bytes(add_bytes())
  let r = interp.call(inst, "nope", [], 100)
  assert r.trap != null
  match r.trap ?? .Unreachable {
    interp.BadExport(_) => assert true
    else => assert false
  }
}

test validate_add {
  if let Ok(m) = decode.decode(add_bytes()) {
    match validate.validate_module(m) {
      Ok(_) => assert true
      else => assert false
    }
  } else {
    assert false
  }
}

test validate_sum {
  if let Ok(m) = decode.decode(sum_bytes()) {
    match validate.validate_module(m) {
      Ok(_) => assert true
      else => assert false
    }
  } else {
    assert false
  }
}

test validate_mem {
  if let Ok(m) = decode.decode(mem_bytes()) {
    match validate.validate_module(m) {
      Ok(_) => assert true
      else => assert false
    }
  } else {
    assert false
  }
}

test validate_div {
  if let Ok(m) = decode.decode(div_bytes()) {
    match validate.validate_module(m) {
      Ok(_) => assert true
      else => assert false
    }
  } else {
    assert false
  }
}

test validate_spin {
  if let Ok(m) = decode.decode(spin_bytes()) {
    match validate.validate_module(m) {
      Ok(_) => assert true
      else => assert false
    }
  } else {
    assert false
  }
}

test select_and_locals_preserve_i64 {
  let code: List[decode.Instr] = [
    .I64Const(4294967297),
    .LocalSet(1),
    .LocalGet(1),
    .I64Const(-4294967298),
    .LocalGet(0),
    .Select,
    .LocalTee(1),
    .Drop,
    .LocalGet(1),
    .End,
  ]
  let m = decode.WasmModule(
    types: [{params: [.I32], results: [.I64]}],
    func_types: [0],
    memories: [],
    exports: [{name: "choose", kind: .Func, index: 0}],
    bodies: [{locals: [.I64], instrs: code}],
  )
  if let Ok(inst) = interp.instantiate(m) {
    assert interp.call(inst, "choose", [.I32(0)], 100).values == [interp.I64(-4294967298)]
    assert interp.call(inst, "choose", [.I32(1)], 100).values == [interp.I64(4294967297)]
  } else {
    test.fail("valid i64 local module rejected")
  }
}

pure control_instance(
  params: List[decode.ValType],
  results: List[decode.ValType],
  locals: List[decode.ValType],
  code: List[decode.Instr],
) -> interp.Instance {
  let m = decode.WasmModule(
    types: [{params: params, results: results}],
    func_types: [0],
    memories: [],
    exports: [{name: "run", kind: .Func, index: 0}],
    bodies: [{locals: locals, instrs: code}],
  )
  if let Ok(inst) = interp.instantiate(m) {
    inst
  } else {
    assert false
    interp.Instance(module: m, memory: interp.empty_memory(0))
  }
}

test direct_call_checks_index_before_type_lookup {
  for index in [-1, 1, 2] {
    let m = decode.WasmModule(
      types: [{params: [], results: []}],
      func_types: [0],
      memories: [],
      exports: [{name: "run", kind: .Func, index: 0}],
      bodies: [{locals: [], instrs: [.Call(index), .End]}],
    )
    assert validate.validate_module(m) == Err(validate.CallIndex(index))
    let unchecked = interp.Instance(module: m, memory: interp.empty_memory(0))
    let result = interp.call(unchecked, "run", [], 10)
    assert result.trap == interp.BadFuncIndex(index)
    assert result.values.is_empty()
  }
}

test if_else_result_false_adds_else_arm {
  let code: List[decode.Instr] = [
    .I32Const(0),
    .If(.Val(.I32)),
    .I32Const(2),
    .Else,
    .I32Const(3),
    .End,
    .I32Const(4),
    .I32Add,
    .End,
  ]
  let inst = control_instance([], [.I32], [], code)
  let r = interp.call(inst, "run", [], 1000)
  assert r.trap == null
  assert first_i32(r) == 7
}

test if_else_result_true_adds_then_arm {
  let code: List[decode.Instr] = [
    .I32Const(1),
    .If(.Val(.I32)),
    .I32Const(2),
    .Else,
    .I32Const(3),
    .End,
    .I32Const(4),
    .I32Add,
    .End,
  ]
  let inst = control_instance([], [.I32], [], code)
  let r = interp.call(inst, "run", [], 1000)
  assert r.trap == null
  assert first_i32(r) == 6
}

test nested_if_else_matches_arms {
  let code: List[decode.Instr] = [
    .I32Const(1),
    .If(.Val(.I32)),
    .I32Const(1),
    .If(.Val(.I32)),
    .I32Const(10),
    .Else,
    .I32Const(20),
    .End,
    .Else,
    .I32Const(30),
    .End,
    .End,
  ]
  let inst = control_instance([], [.I32], [], code)
  let r = interp.call(inst, "run", [], 1000)
  assert r.trap == null
  assert first_i32(r) == 10
  let outer_false: List[decode.Instr] = [
    .I32Const(0),
    .If(.Val(.I32)),
    .I32Const(1),
    .If(.Val(.I32)),
    .I32Const(10),
    .Else,
    .I32Const(20),
    .End,
    .Else,
    .I32Const(30),
    .End,
    .End,
  ]
  let inst2 = control_instance([], [.I32], [], outer_false)
  let r2 = interp.call(inst2, "run", [], 1000)
  assert r2.trap == null
  assert first_i32(r2) == 30
}

test br_to_function_label_zero_frames {
  let code: List[decode.Instr] = [.I32Const(1), .Br(0), .End]
  let inst = control_instance([], [.I32], [], code)
  let r = interp.call(inst, "run", [], 100)
  assert r.trap == null
  assert first_i32(r) == 1
}

test br_if_to_function_label_zero_frames {
  let code: List[decode.Instr] = [
    .I32Const(4),
    .LocalGet(0),
    .BrIf(0),
    .Drop,
    .I32Const(0),
    .End,
  ]
  let inst = control_instance([.I32], [.I32], [], code)
  let taken = interp.call(inst, "run", [.I32(1)], 1000)
  assert taken.trap == null
  assert first_i32(taken) == 4
  let fallthrough = interp.call(inst, "run", [.I32(0)], 1000)
  assert fallthrough.trap == null
  assert first_i32(fallthrough) == 0
}

test br_to_function_label_from_block {
  let code: List[decode.Instr] = [
    .Block(.Empty),
    .I32Const(4),
    .Br(1),
    .End,
    .I32Const(0),
    .End,
  ]
  let inst = control_instance([], [.I32], [], code)
  let r = interp.call(inst, "run", [], 1000)
  assert r.trap == null
  assert first_i32(r) == 4
}

test br_result_takes_stack_top {
  let code: List[decode.Instr] = [
    .Block(.Val(.I32)),
    .I32Const(11),
    .I32Const(22),
    .Br(0),
    .End,
    .End,
  ]
  let inst = control_instance([], [.I32], [], code)
  let r = interp.call(inst, "run", [], 1000)
  assert r.trap == null
  assert first_i32(r) == 22
}

test br_if_result_takes_stack_top {
  let code: List[decode.Instr] = [
    .Block(.Val(.I32)),
    .I32Const(11),
    .I32Const(22),
    .LocalGet(0),
    .BrIf(0),
    .Drop,
    .End,
    .End,
  ]
  let inst = control_instance([.I32], [.I32], [], code)
  let taken = interp.call(inst, "run", [.I32(1)], 1000)
  assert taken.trap == null
  assert first_i32(taken) == 22
  let not_taken = interp.call(inst, "run", [.I32(0)], 1000)
  assert not_taken.trap == null
  assert first_i32(not_taken) == 11
}

test loop_backedge_keeps_zero_values {
  let code: List[decode.Instr] = [
    .Loop(.Val(.I32)),
    .LocalGet(0),
    .LocalGet(0),
    .I32Const(1),
    .I32Add,
    .LocalTee(0),
    .I32Const(3),
    .I32LtS,
    .BrIf(0),
    .End,
    .End,
  ]
  let inst = control_instance([], [.I32], [.I32], code)
  let r = interp.call(inst, "run", [], 1000)
  assert r.trap == null
  assert first_i32(r) == 2
}

pure typed_instance(code: List[decode.Instr]) -> interp.Instance {
  let m = decode.WasmModule(
    types: [{params: [.I32, .I64], results: [.I32]}],
    func_types: [0],
    memories: [{flags: 0, min: 1, max: 0}],
    exports: [{name: "f", kind: .Func, index: 0}],
    bodies: [{locals: [.I32], instrs: code}],
  )
  interp.Instance(module: m, memory: interp.empty_memory(1))
}

test arguments_must_match_the_function_type {
  let inst = typed_instance([.LocalGet(2), .End])
  assert interp.call(inst, "f", [.I32(1), .I64(2)], 10).values == [interp.I32(0)]
  let wrong: List[List[interp.Value]] = [
    [],
    [.I32(1)],
    [.I32(1), .I64(2), .I32(100)],
    [.I64(1), .I32(2)],
    [.F32(1), .I64(2)],
    [.I32(2147483648), .I64(2)],
    [.I32(-2147483649), .I64(2)],
    [.I32(4294967295), .I64(2)],
  ]
  for args in wrong {
    for result in [interp.call(inst, "f", args, 10), interp.invoke(inst, 0, args, 10)] {
      assert result.trap == interp.BadArguments
      assert result.values.is_empty()
      assert result.fuel == 10
    }
  }
}

test unchecked_offsets_trap_without_overflow {
  for offset in [65533, 4294967296, 9223372036854775807] {
    let load = typed_instance([.I32Const(-1), .I32Load({align: 2, offset: offset}), .End])
    let store = typed_instance([.I32Const(-1), .I32Const(1), .I32Store({align: 2, offset: offset}), .I32Const(0), .End])
    for inst in [load, store] {
      assert interp.call(inst, "f", [.I32(1), .I64(2)], 10).trap == interp.OutOfBoundsMemoryAccess
    }
  }
}
