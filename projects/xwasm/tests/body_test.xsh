use decode
use validate

pure check_body(code: List[decode.Instr]) -> Result[Unit, validate.ValidateError] {
  let m = decode.WasmModule(
    types: [{params: [], results: []}],
    func_types: [0],
    memories: [],
    exports: [],
    bodies: [{locals: [], instrs: code}],
  )
  validate.validate_module(m)
}

pure check_typed_body(
  params: List[decode.ValType],
  results: List[decode.ValType],
  locals: List[decode.ValType],
  code: List[decode.Instr],
) -> Result[Unit, validate.ValidateError] {
  let m = decode.WasmModule(
    types: [{params: params, results: results}],
    func_types: [0],
    memories: [],
    exports: [],
    bodies: [{locals: locals, instrs: code}],
  )
  validate.validate_module(m)
}

test empty_function {
  assert check_body([.End]) is Ok(_)
}

test missing_add_operands {
  assert check_body([.I32Add, .End]) is Err(.StackUnderflow)
}

test unknown_local {
  assert check_body([.LocalGet(0), .End]) is Err(.LocalIndex(0))
}

test unknown_local_set {
  assert check_body([.I32Const(0), .LocalSet(0), .End]) is Err(.LocalIndex(0))
}

test unknown_local_tee {
  assert check_body([.I32Const(0), .LocalTee(0), .End]) is Err(.LocalIndex(0))
}

test unknown_local_declared_bound {
  assert check_typed_body(
    [.I32],
    [],
    [.I64],
    [.I32Const(0), .LocalSet(0), .I64Const(0), .LocalSet(1), .LocalGet(2), .End],
  ) is Err(.LocalIndex(2))
}

test local_get_parameter_type {
  assert check_typed_body([.I32], [.I32], [], [.LocalGet(0), .End]) is Ok(_)
}

test local_get_declared_local_type {
  assert check_typed_body([], [.I64], [.I64], [.I64Const(1), .LocalSet(0), .LocalGet(0), .End]) is Ok(_)
}

test local_set_parameter_type {
  assert check_typed_body([.I32], [], [], [.I32Const(1), .LocalSet(0), .End]) is Ok(_)
}

test local_set_declared_local_type {
  assert check_typed_body([], [], [.I64], [.I64Const(1), .LocalSet(0), .End]) is Ok(_)
}

test local_tee_parameter_type {
  assert check_typed_body([.I32], [.I32], [], [.I32Const(2), .LocalTee(0), .LocalGet(0), .I32Add, .End]) is Ok(_)
}

test local_tee_declared_local_type {
  assert check_typed_body([], [.I32], [.I32], [.I32Const(7), .LocalTee(0), .End]) is Ok(_)
}

test local_param_and_declared_indices {
  assert check_typed_body(
    [.I32],
    [.I64],
    [.I64],
    [.I32Const(1), .LocalSet(0), .I64Const(2), .LocalSet(1), .LocalGet(1), .End],
  ) is Ok(_)
}

test local_get_parameter_wrong_result {
  assert check_typed_body([.I32], [.I64], [], [.LocalGet(0), .End]) is Err(.StackTypeMismatch)
}

test local_get_declared_wrong_result {
  assert check_typed_body([], [.I32], [.I64], [.LocalGet(0), .End]) is Err(.StackTypeMismatch)
}

test local_set_parameter_wrong_type {
  assert check_typed_body([.I32], [], [], [.I64Const(1), .LocalSet(0), .End]) is Err(.StackTypeMismatch)
}

test local_set_declared_wrong_type {
  assert check_typed_body([], [], [.I64], [.I32Const(1), .LocalSet(0), .End]) is Err(.StackTypeMismatch)
}

test local_set_underflow {
  assert check_typed_body([.I32], [], [], [.LocalSet(0), .End]) is Err(.StackUnderflow)
}

test local_tee_wrong_type {
  assert check_typed_body([.I32], [], [], [.I64Const(1), .LocalTee(0), .Drop, .End]) is Err(.StackTypeMismatch)
}

test local_tee_underflow {
  assert check_typed_body([.I32], [], [], [.LocalTee(0), .Drop, .End]) is Err(.StackUnderflow)
}

test unknown_function {
  assert check_body([.Call(1), .End]) is Err(.CallIndex(1))
}

test unknown_label {
  assert check_body([.Br(1), .End]) is Err(.BrIndex(1))
}

test extra_result {
  assert check_body([.I32Const(0), .End]) is Err(.StackTypeMismatch)
}

test missing_end {
  assert check_body([.Nop]) is Err(.MissingEnd)
}

pure store_module(address: Int, value: Int, opcode: Int, alignment: Int) -> Bytes {
  let header = [0, 97, 115, 109, 1, 0, 0, 0, 1, 4, 1, 96, 0, 0, 3, 2, 1, 0]
  let memory = [5, 3, 1, 0, 1]
  let code = [10, 11, 1, 9, 0, address, 0, value, 0, opcode, alignment, 0, 11]
  bytes.from_ints([@header, @memory, @code])?
}

test i64_store_widths {
  for op in [[55, 3], [60, 0], [61, 1], [62, 2]] {
    if let Ok(valid) = decode.decode(store_module(65, 66, op[0], op[1])) {
      assert validate.validate_module(valid) is Ok(_)
    } else {
      test.fail("valid store decode")
    }

    if let Ok(invalid) = decode.decode(store_module(65, 65, op[0], op[1])) {
      assert validate.validate_module(invalid) is Err(.StackTypeMismatch)
    } else {
      test.fail("invalid store decode")
    }
  }
}

test reversed_store_operands {
  if let Ok(m) = decode.decode(store_module(66, 65, 55, 3)) {
    assert validate.validate_module(m) is Err(.StackTypeMismatch)
  } else {
    test.fail("reversed store decode")
  }
}

test store_without_memory {
  let arg = decode.MemArg(align: 3, offset: 0)
  assert check_body([.I32Const(0), .I64Const(0), .I64Store(arg), .End]) is Err(.MemoryIndex(0))
}

test load_without_memory {
  let arg = decode.MemArg(align: 2, offset: 0)
  assert check_body([.I32Const(0), .I32Load(arg), .Drop, .End]) is Err(.MemoryIndex(0))
}

test select_operands_must_match {
  assert check_body([.I32Const(1), .I64Const(2), .I32Const(0), .Select, .Drop, .End]) is Err(.StackTypeMismatch)
}

test select_result_retains_type {
  let code: List[decode.Instr] = [.I64Const(1), .I64Const(2), .I32Const(0), .Select, .End]
  assert check_typed_body([], [.I64], [], code) is Ok(_)
  assert check_typed_body([], [.I32], [], code) is Err(.StackTypeMismatch)
}

test ordered_results {
  let code: List[decode.Instr] = [.I32Const(1), .I64Const(2), .End]
  assert check_typed_body([], [.I32, .I64], [], code) is Ok(_)
  assert check_typed_body([], [.I64, .I64], [], code) is Err(.StackTypeMismatch)
}
