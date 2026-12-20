##! Structured block/loop/if/else control-flow validation regressions.
##! Each case maps to a bounded WAT differential vector recorded in
##! PARITY.md for the pinned WABT validator.

use decode
use encode
use validate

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

pure check_body(code: List[decode.Instr]) -> Result[Unit, validate.ValidateError] {
  check_typed_body([], [], [], code)
}

pure check_memory_body(
  results: List[decode.ValType],
  code: List[decode.Instr],
) -> Result[Unit, validate.ValidateError] {
  let m = decode.WasmModule(
    types: [{params: [], results: results}],
    func_types: [0],
    memories: [{flags: 0, min: 1, max: -1}],
    exports: [],
    bodies: [{locals: [], instrs: code}],
  )
  validate.validate_module(m)
}

pure if_else_binary() -> Bytes {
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
      10,
      14,
      1,
      12,
      0,
      65,
      1,
      4,
      127,
      65,
      2,
      5,
      65,
      3,
      11,
      11,
    ],
  )?
}

pure malformed_module(body: List[Int]) -> Bytes {
  let header = [0, 97, 115, 109, 1, 0, 0, 0, 1, 4, 1, 96, 0, 0, 3, 2, 1, 0]
  let body_size = body.len() + 1
  let payload_size = body_size + 2
  let code = [@[10, payload_size, 1, body_size, 0], @body]
  bytes.from_ints([@header, @code])?
}

test control_block_result_i32 {
  let code: List[decode.Instr] = [.Block(.Val(.I32)), .I32Const(7), .End, .End]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
  assert check_typed_body([], [.I64], [], code) is Err(.StackTypeMismatch)
}

test control_if_else_result_i32 {
  let code: List[decode.Instr] = [
    .I32Const(1),
    .If(.Val(.I32)),
    .I32Const(2),
    .Else,
    .I32Const(3),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_if_without_else_empty_result {
  let code: List[decode.Instr] = [.I32Const(1), .If(.Empty), .Nop, .End, .End]
  assert check_typed_body([], [], [], code) is Ok(_)
}

test control_nested_block_if_else {
  let code: List[decode.Instr] = [
    .LocalGet(0),
    .If(.Val(.I32)),
    .Block(.Val(.I32)),
    .I32Const(1),
    .End,
    .Else,
    .I32Const(2),
    .End,
    .End,
  ]
  assert check_typed_body([.I32], [.I32], [], code) is Ok(_)
}

test control_branch_to_block_result {
  let code: List[decode.Instr] = [
    .Block(.Val(.I32)),
    .I32Const(1),
    .Br(0),
    .I32Const(2),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_branch_if_block_result {
  let code: List[decode.Instr] = [
    .Block(.Val(.I32)),
    .I32Const(5),
    .I32Const(1),
    .BrIf(0),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_loop_label_has_no_result_operands {
  let code: List[decode.Instr] = [.Loop(.Val(.I32)), .Br(0), .End, .End]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_block_branch_requires_result {
  let code: List[decode.Instr] = [.Block(.Val(.I32)), .Br(0), .End, .End]
  assert check_typed_body([], [.I32], [], code) is Err(.StackUnderflow)
}

test control_branch_to_function_label {
  let code: List[decode.Instr] = [.I32Const(1), .Br(0), .End]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_branch_from_block_to_function_label {
  let code: List[decode.Instr] = [
    .Block(.Empty),
    .I32Const(4),
    .Br(1),
    .End,
    .I32Const(0),
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_branch_from_loop_to_block_result {
  let code: List[decode.Instr] = [
    .Block(.Val(.I32)),
    .Loop(.Empty),
    .I32Const(9),
    .Br(1),
    .End,
    .I32Const(0),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_return_types_result {
  let code: List[decode.Instr] = [.I32Const(1), .Return, .End]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_return_wrong_type {
  let code: List[decode.Instr] = [.I64Const(1), .Return, .End]
  assert check_typed_body([], [.I32], [], code) is Err(.StackTypeMismatch)
}

test control_return_underflow {
  assert check_typed_body([], [.I32], [], [.Return, .End]) is Err(.StackUnderflow)
}

test control_unreachable_function_result {
  assert check_typed_body([], [.I32], [], [.Unreachable, .End]) is Ok(_)
}

test control_unreachable_polymorphic_operands {
  let code: List[decode.Instr] = [.Unreachable, .I32Add, .I64Const(1), .Drop, .End]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_unreachable_select_unknown_operands {
  assert check_typed_body([], [.I32], [], [.Unreachable, .Select, .End]) is Ok(_)
}

test control_unreachable_inside_block_result {
  let code: List[decode.Instr] = [.Block(.Val(.I32)), .Unreachable, .End, .End]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_if_else_branch_to_function {
  let code: List[decode.Instr] = [
    .I32Const(1),
    .If(.Val(.I32)),
    .I32Const(2),
    .Br(1),
    .Else,
    .I32Const(3),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Ok(_)
}

test control_select_in_block_result_i64 {
  let code: List[decode.Instr] = [
    .Block(.Val(.I64)),
    .I64Const(1),
    .I64Const(2),
    .I32Const(0),
    .Select,
    .End,
    .End,
  ]
  assert check_typed_body([], [.I64], [], code) is Ok(_)
}

test control_memory_load_inside_block {
  let arg = decode.MemArg(align: 2, offset: 0)
  let load: List[decode.Instr] = [
    .Block(.Val(.I32)),
    .I32Const(0),
    .I32Load(arg),
    .End,
    .End,
  ]
  assert check_memory_body([.I32], load) is Ok(_)
  assert check_memory_body([.I64], load) is Err(.StackTypeMismatch)
}

test control_store_inside_block {
  let arg = decode.MemArg(align: 3, offset: 0)
  let code: List[decode.Instr] = [
    .Block(.Val(.I32)),
    .I32Const(0),
    .I64Const(1),
    .I64Store(arg),
    .I32Const(5),
    .End,
    .End,
  ]
  assert check_memory_body([.I32], code) is Ok(_)
  let bad: List[decode.Instr] = [
    .Block(.Val(.I32)),
    .I32Const(0),
    .I32Const(1),
    .I64Store(arg),
    .I32Const(5),
    .End,
    .End,
  ]
  assert check_memory_body([.I32], bad) is Err(.StackTypeMismatch)
}

test control_if_result_without_else_rejected {
  let code: List[decode.Instr] = [
    .I32Const(1),
    .If(.Val(.I32)),
    .I32Const(2),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Err(.StackUnderflow)
}

test control_if_unreachable_without_else_rejected {
  let code: List[decode.Instr] = [
    .I32Const(1),
    .If(.Val(.I32)),
    .Unreachable,
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Err(.StackUnderflow)
}

test control_if_then_result_mismatch {
  let code: List[decode.Instr] = [
    .I32Const(1),
    .If(.Val(.I32)),
    .I64Const(2),
    .Else,
    .I32Const(3),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Err(.StackTypeMismatch)
}

test control_if_else_result_mismatch {
  let code: List[decode.Instr] = [
    .I32Const(1),
    .If(.Val(.I32)),
    .I32Const(2),
    .Else,
    .I64Const(3),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Err(.StackTypeMismatch)
}

test control_if_condition_wrong_type {
  let code: List[decode.Instr] = [
    .I64Const(1),
    .If(.Val(.I32)),
    .I32Const(2),
    .Else,
    .I32Const(3),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Err(.StackTypeMismatch)
}

test control_block_extra_value_rejected {
  let code: List[decode.Instr] = [
    .Block(.Val(.I32)),
    .I32Const(1),
    .I32Const(2),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Err(.StackTypeMismatch)
}

test control_block_result_mismatch {
  let code: List[decode.Instr] = [.Block(.Val(.I32)), .I64Const(1), .End, .End]
  assert check_typed_body([], [.I32], [], code) is Err(.StackTypeMismatch)
}

test control_block_missing_result {
  let code: List[decode.Instr] = [.Block(.Val(.I32)), .End, .End]
  assert check_typed_body([], [.I32], [], code) is Err(.StackUnderflow)
}

test control_loop_end_result_mismatch {
  let code: List[decode.Instr] = [.Loop(.Val(.I32)), .I64Const(1), .End, .End]
  assert check_typed_body([], [.I32], [], code) is Err(.StackTypeMismatch)
}

test control_duplicate_else_rejected {
  let code: List[decode.Instr] = [
    .LocalGet(0),
    .If(.Empty),
    .Nop,
    .Else,
    .Nop,
    .Else,
    .Nop,
    .End,
    .End,
  ]
  assert check_typed_body([.I32], [], [], code) is Err(.UnbalancedBlock)
}

test control_else_without_if_in_block {
  let code: List[decode.Instr] = [.Block(.Empty), .Else, .End, .End]
  assert check_body(code) is Err(.UnbalancedBlock)
}

test control_else_at_function_scope {
  assert check_body([.Nop, .Else, .Nop, .End]) is Err(.UnbalancedBlock)
}

test control_else_without_if_in_loop {
  let code: List[decode.Instr] = [.Loop(.Empty), .Else, .End, .End]
  assert check_body(code) is Err(.UnbalancedBlock)
}

test control_branch_index_out_of_range {
  let code: List[decode.Instr] = [.Block(.Empty), .Br(2), .End, .End]
  assert check_body(code) is Err(.BrIndex(2))
}

test control_block_branch_result_mismatch {
  let code: List[decode.Instr] = [.Block(.Val(.I32)), .I64Const(1), .Br(0), .End, .End]
  assert check_typed_body([], [.I32], [], code) is Err(.StackTypeMismatch)
}

test control_br_if_condition_wrong_type {
  let code: List[decode.Instr] = [.Block(.Empty), .LocalGet(0), .BrIf(0), .End, .End]
  assert check_typed_body([.I64], [], [], code) is Err(.StackTypeMismatch)
}

test control_br_if_label_underflow {
  let code: List[decode.Instr] = [
    .Block(.Val(.I32)),
    .I32Const(1),
    .BrIf(0),
    .Drop,
    .I32Const(2),
    .End,
    .End,
  ]
  assert check_typed_body([], [.I32], [], code) is Err(.StackUnderflow)
}

test control_branch_function_result_underflow {
  assert check_typed_body([], [.I32], [], [.Br(0), .End]) is Err(.StackUnderflow)
}

test control_function_missing_result {
  assert check_typed_body([], [.I32], [], [.Nop, .End]) is Err(.StackUnderflow)
}

test control_stray_end_after_function {
  assert check_body([.End, .End]) is Err(.UnbalancedBlock)
  assert check_body([.End, .Nop]) is Err(.UnbalancedBlock)
}

test control_nested_missing_end {
  assert check_body([.Block(.Empty), .Nop]) is Err(.MissingEnd)
}

test control_call_result_inside_block {
  let callee: List[decode.Instr] = [.I32Const(7), .End]
  let caller: List[decode.Instr] = [.Block(.Val(.I32)), .Call(0), .End, .End]
  let m = decode.WasmModule(
    types: [{params: [], results: [.I32]}, {params: [], results: [.I32]}],
    func_types: [0, 1],
    memories: [],
    exports: [],
    bodies: [{locals: [], instrs: callee}, {locals: [], instrs: caller}],
  )
  assert validate.validate_module(m) is Ok(_)
  let wrong = decode.WasmModule(
    types: [{params: [], results: [.I32]}, {params: [], results: [.I64]}],
    func_types: [0, 1],
    memories: [],
    exports: [],
    bodies: [{locals: [], instrs: callee}, {locals: [], instrs: [.Block(.Val(.I64)), .Call(0), .End, .End]}],
  )
  assert validate.validate_module(wrong) is Err(.StackTypeMismatch)
}

test control_if_else_binary_roundtrip {
  if let Ok(m) = decode.decode(if_else_binary()) {
    assert m.bodies[0].instrs.len() == 7
    assert m.bodies[0].instrs[1] == .If(.Val(.I32))
    assert m.bodies[0].instrs[3] == .Else
    assert validate.validate_module(m) is Ok(_)
    if let Ok(out) = encode.encode(m) {
      assert out == if_else_binary()
    } else {
      test.fail("if/else re-encode")
    }
  } else {
    test.fail("if/else decode")
  }
}

test control_decode_malformed_block_type {
  let m = malformed_module([2, 65, 11, 11])
  assert decode.decode(m) is Err(.BadBlockType(65))
}

test control_decode_missing_end_rejected_by_validator {
  if let Ok(m) = decode.decode(malformed_module([1])) {
    assert validate.validate_module(m) is Err(.MissingEnd)
  } else {
    test.fail("missing end decode")
  }
}

test control_decode_stray_end_rejected_by_validator {
  if let Ok(m) = decode.decode(malformed_module([11, 11])) {
    assert validate.validate_module(m) is Err(.UnbalancedBlock)
  } else {
    test.fail("stray end decode")
  }
}

test control_decode_else_without_if_rejected_by_validator {
  if let Ok(m) = decode.decode(malformed_module([5, 11])) {
    assert validate.validate_module(m) is Err(.UnbalancedBlock)
  } else {
    test.fail("stray else decode")
  }
}
