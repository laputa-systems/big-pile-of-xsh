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

test empty_function {
  assert check_body([.End]) is Ok(_)
}

test missing_add_operands {
  assert check_body([.I32Add, .End]) is Err(.StackUnderflow)
}

test unknown_local {
  assert check_body([.LocalGet(0), .End]) is Err(.LocalIndex(0))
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
