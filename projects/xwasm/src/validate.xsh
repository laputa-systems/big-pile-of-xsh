##! Stack-type validator for the scoped xwasm core.
##! Checks module-level indices, function/type consistency, and a
##! control-flow stack discipline (unknown value = Any) for function
##! bodies. It validates only what the decoder produces; unsupported
##! constructs return explicit `Unsupported` errors rather than
##! silently passing.

use decode

## Validation failure kinds.
export enum ValidateError {
    FuncTypeIndex(Int),
    BodyCount(Int, Int),
    TypeIndex(Int),
    LocalIndex(Int),
    CallIndex(Int),
    BrIndex(Int),
    StackUnderflow,
    StackTypeMismatch,
    BadAlignment(Int),
    UnbalancedBlock,
    MissingEnd,
    Unsupported(Int),
    MemoryIndex(Int),
    GlobalIndex(Int),
    BadMemoryLimit,
    BadExportIndex(Int),
    DuplicateExport(Str),
}

## Stack entry: a concrete value type or Unknown (any).
export enum StackVal { Known(decode.ValType), Unknown }

## Legacy frame shape retained for API compatibility.
export type Frame = {result: decode.BlockType, height: Int, unreachable: Bool}

## Kind of a control frame on the validation stack.
export enum FrameKind { Func, Block, Loop, If }

## A control frame with its label and end result types.
export type ControlFrame = {
  frame: Frame,
  kind: FrameKind,
  end_types: List[decode.ValType],
  label_types: List[decode.ValType],
  has_else: Bool,
}

## Result of popping one stack value.
export type StackPop = {stack: List[StackVal], val: StackVal}

## Validates a decoded module structurally.
export pure validate_module(m: decode.WasmModule) -> Result[Unit, ValidateError] {
  var i: Int = 0
  while i < m.func_types.len() {
    if m.func_types[i] < 0 or m.func_types[i] >= m.types.len() {
      return Err(FuncTypeIndex(m.func_types[i]))
    }

    i = i + 1
  }

  if m.func_types.len() != m.bodies.len() {
    return Err(BodyCount(m.func_types.len(), m.bodies.len()))
  }

  return Err(BadMemoryLimit) when m.memories.len() > 1

  var j: Int = 0
  while j < m.memories.len() {
    if m.memories[j].flags == 1 and m.memories[j].min > m.memories[j].max {
      return Err(BadMemoryLimit)
    }

    return Err(BadMemoryLimit) when m.memories[j].min > 65536

    return Err(BadMemoryLimit) when m.memories[j].flags == 1 and m.memories[j].max > 65536

    j = j + 1
  }

  var k: Int = 0
  while k < m.exports.len() {
    let e = m.exports[k]
    match e.kind {
      decode.Func => return Err(BadExportIndex(e.index)) when e.index < 0 or e.index >= m.bodies.len()
      decode.Table => return Err(Unsupported(1))
      decode.Mem => return Err(BadExportIndex(e.index)) when e.index < 0 or e.index >= m.memories.len()
      decode.Global => return Err(Unsupported(3))
    }

    var q: Int = 0
    while q < k {
      return Err(DuplicateExport(e.name)) when m.exports[q].name == e.name

      q = q + 1
    }

    k = k + 1
  }

  var f: Int = 0
  while f < m.bodies.len() {
    validate_body(m, f)
    f = f + 1
  }

  Ok(())
}

pure local_count(m: decode.WasmModule, func: Int) -> Int {
  let ti = m.func_types[func]
  m.types[ti].params.len() + m.bodies[func].locals.len()
}

pure local_type(m: decode.WasmModule, func: Int, idx: Int) -> decode.ValType {
  let ti = m.func_types[func]
  let params = m.types[ti].params
  if idx < params.len() {
    params[idx]
  } else {
    m.bodies[func].locals[idx - params.len()]
  }
}

pure push(st: List[StackVal], v: StackVal) -> List[StackVal] {
  st + [v]
}

pure push_vals(st: List[StackVal], types: List[decode.ValType]) -> List[StackVal] {
  var cur: List[StackVal] = st
  for t in types {
    cur = push(cur, Known(t))
  }

  cur
}

pure drop_last(st: List[StackVal]) -> List[StackVal] {
  var out: List[StackVal] = []
  var i: Int = 0
  while i < st.len() - 1 {
    out = out + [st[i]]
    i = i + 1
  }

  out
}

pure trim_to(st: List[StackVal], height: Int) -> List[StackVal] {
  var out: List[StackVal] = []
  var i: Int = 0
  while i < height and i < st.len() {
    out = out + [st[i]]
    i = i + 1
  }

  out
}

pure drop_last_frames(fr: List[ControlFrame]) -> List[ControlFrame] {
  var out: List[ControlFrame] = []
  var i: Int = 0
  while i < fr.len() - 1 {
    out = out + [fr[i]]
    i = i + 1
  }

  out
}

pure new_frame(
  kind: FrameKind,
  bt: decode.BlockType,
  end_types: List[decode.ValType],
  label_types: List[decode.ValType],
  height: Int,
) -> ControlFrame {
  {
    frame: {result: bt, height: height, unreachable: false},
    kind: kind,
    end_types: end_types,
    label_types: label_types,
    has_else: false,
  }
}

pure with_unreachable(f: ControlFrame) -> ControlFrame {
  {
    frame: {result: f.frame.result, height: f.frame.height, unreachable: true},
    kind: f.kind,
    end_types: f.end_types,
    label_types: f.label_types,
    has_else: f.has_else,
  }
}

pure with_else(f: ControlFrame) -> ControlFrame {
  {
    frame: {result: f.frame.result, height: f.frame.height, unreachable: false},
    kind: f.kind,
    end_types: f.end_types,
    label_types: f.label_types,
    has_else: true,
  }
}

pure pop_val(st: List[StackVal], frames: List[ControlFrame]) -> Result[StackPop, ValidateError] {
  return Err(UnbalancedBlock) when frames.is_empty()
  let f: ControlFrame = frames[-1]
  if st.len() <= f.frame.height {
    if f.frame.unreachable and st.len() == f.frame.height {
      Ok({stack: st, val: Unknown})
    } else {
      Err(StackUnderflow)
    }
  } else {
    let last: StackVal = st[-1]
    Ok({stack: drop_last(st), val: last})
  }
}

pure pop_expect(
  st: List[StackVal],
  frames: List[ControlFrame],
  want: decode.ValType,
) -> Result[List[StackVal], ValidateError] {
  let popped = pop_val(st, frames)?
  match popped.val {
    Unknown => Ok(popped.stack)
    Known(t) => if t == want { Ok(popped.stack) } else { Err(StackTypeMismatch) }
  }
}

pure pop_any(st: List[StackVal], frames: List[ControlFrame]) -> Result[List[StackVal], ValidateError] {
  let popped = pop_val(st, frames)?
  Ok(popped.stack)
}

pure pop_vals(
  st: List[StackVal],
  frames: List[ControlFrame],
  types: List[decode.ValType],
) -> Result[List[StackVal], ValidateError] {
  var cur: List[StackVal] = st
  var i: Int = types.len() - 1
  while i >= 0 {
    cur = pop_expect(cur, frames, types[i])?
    i = i - 1
  }

  Ok(cur)
}

pure block_result(bt: decode.BlockType) -> List[decode.ValType] {
  match bt {
    decode.Empty => []
    decode.Val(t) => [t]
  }
}

pure select_type(a: StackVal, b: StackVal) -> Result[StackVal, ValidateError] {
  match a {
    Known(ta) => {
      return Err(StackTypeMismatch) when ta == .FuncRef or ta == .ExternRef
      match b {
        Known(tb) => {
          return Err(StackTypeMismatch) when ta != tb
          return Err(StackTypeMismatch) when tb == .FuncRef or tb == .ExternRef
          Ok(Known(ta))
        }
        Unknown => Ok(Known(ta))
      }
    }
    Unknown => {
      match b {
        Known(tb) => {
          return Err(StackTypeMismatch) when tb == .FuncRef or tb == .ExternRef
          Ok(Known(tb))
        }
        Unknown => Ok(Unknown)
      }
    }
  }
}

pure validate_body(m: decode.WasmModule, func: Int) -> Result[Unit, ValidateError] {
  let ti = m.func_types[func]
  let ft = m.types[ti]
  let body = m.bodies[func]
  var stack: List[StackVal] = []
  var frames: List[ControlFrame] = [new_frame(.Func, .Empty, ft.results, ft.results, 0)]
  var pc: Int = 0
  while pc < body.instrs.len() {
    let ins = body.instrs[pc]
    match ins {
      decode.Unreachable => {
        let top: ControlFrame = frames[-1]
        stack = trim_to(stack, top.frame.height)
        frames = drop_last_frames(frames) + [with_unreachable(top)]
      }
      decode.Nop => {}
      decode.Block(bt) => {
        let results = block_result(bt)
        frames = frames + [new_frame(.Block, bt, results, results, stack.len())]
      }
      decode.Loop(bt) => {
        let results = block_result(bt)
        frames = frames + [new_frame(.Loop, bt, results, [], stack.len())]
      }
      decode.If(bt) => {
        stack = pop_expect(stack, frames, .I32)?
        let results = block_result(bt)
        frames = frames + [new_frame(.If, bt, results, results, stack.len())]
      }
      decode.Else => {
        return Err(UnbalancedBlock) when frames.is_empty()
        let f: ControlFrame = frames[-1]
        return Err(UnbalancedBlock) unless f.kind == .If and ! f.has_else
        stack = pop_vals(stack, frames, f.end_types)?
        return Err(StackTypeMismatch) when stack.len() != f.frame.height
        stack = trim_to(stack, f.frame.height)
        frames = drop_last_frames(frames) + [with_else(f)]
      }
      decode.End => {
        return Err(UnbalancedBlock) when frames.is_empty()
        let f: ControlFrame = frames[-1]
        stack = pop_vals(stack, frames, f.end_types)?
        return Err(StackTypeMismatch) when stack.len() != f.frame.height
        return Err(StackUnderflow) when f.kind == .If and ! f.has_else and ! f.end_types.is_empty()
        frames = drop_last_frames(frames)
        if f.kind == .Func {
          return Err(UnbalancedBlock) when pc + 1 < body.instrs.len()
        }

        stack = trim_to(stack, f.frame.height)
        stack = push_vals(stack, f.end_types)
      }
      decode.Br(d) => {
        return Err(BrIndex(d)) when d < 0 or d >= frames.len()
        let target_idx = frames.len() - 1 - d
        let target: ControlFrame = frames[target_idx]
        stack = pop_vals(stack, frames, target.label_types)?
        let top: ControlFrame = frames[-1]
        stack = trim_to(stack, top.frame.height)
        frames = drop_last_frames(frames) + [with_unreachable(top)]
      }
      decode.BrIf(d) => {
        stack = pop_expect(stack, frames, .I32)?
        return Err(BrIndex(d)) when d < 0 or d >= frames.len()
        let target_idx = frames.len() - 1 - d
        let target: ControlFrame = frames[target_idx]
        stack = pop_vals(stack, frames, target.label_types)?
        stack = push_vals(stack, target.label_types)
      }
      decode.Return => {
        stack = pop_vals(stack, frames, ft.results)?
        let top: ControlFrame = frames[-1]
        stack = trim_to(stack, top.frame.height)
        frames = drop_last_frames(frames) + [with_unreachable(top)]
      }
      decode.Call(idx) => {
        return Err(CallIndex(idx)) when idx < 0 or idx >= m.func_types.len()
        let call_idx = idx
        let cft = m.types[m.func_types[call_idx]]
        var a: Int = cft.params.len() - 1
        while a >= 0 {
          stack = pop_expect(stack, frames, cft.params[a])?
          a = a - 1
        }

        for rt in cft.results {
          stack = push(stack, Known(rt))
        }
      }
      decode.Drop => stack = pop_any(stack, frames)?
      decode.Select => {
        stack = pop_expect(stack, frames, .I32)?
        let a = pop_val(stack, frames)?
        let b = pop_val(a.stack, frames)?
        let selected = select_type(a.val, b.val)?
        stack = push(b.stack, selected)
      }
      decode.LocalGet(idx) => {
        let local_idx = idx
        if local_idx < 0 or local_idx >= local_count(m, func) { return Err(LocalIndex(local_idx)) }
        let lt = local_type(m, func, local_idx)
        stack = push(stack, Known(lt))
      }
      decode.LocalSet(idx) => {
        let local_idx = idx
        if local_idx < 0 or local_idx >= local_count(m, func) { return Err(LocalIndex(local_idx)) }
        let lt = local_type(m, func, local_idx)
        stack = pop_expect(stack, frames, lt)?
      }
      decode.LocalTee(idx) => {
        let local_idx = idx
        if local_idx < 0 or local_idx >= local_count(m, func) { return Err(LocalIndex(local_idx)) }
        let lt = local_type(m, func, local_idx)
        stack = pop_expect(stack, frames, lt)?
        stack = push(stack, Known(lt))
      }
      decode.GlobalGet(_) => return Err(Unsupported(35))
      decode.GlobalSet(_) => return Err(Unsupported(36))
      decode.I32Const(_) => stack = push(stack, Known(.I32))
      decode.I64Const(_) => stack = push(stack, Known(.I64))
      decode.F32Const(_) => stack = push(stack, Known(.F32))
      decode.F64Const(_) => stack = push(stack, Known(.F64))
      decode.I32Load(arg) => stack = validate_load(stack, frames, m.memories, arg, 2, .I32)?
      decode.I32Load8U(arg) => stack = validate_load(stack, frames, m.memories, arg, 0, .I32)?
      decode.I32Load8S(arg) => stack = validate_load(stack, frames, m.memories, arg, 0, .I32)?
      decode.I32Load16U(arg) => stack = validate_load(stack, frames, m.memories, arg, 1, .I32)?
      decode.I32Load16S(arg) => stack = validate_load(stack, frames, m.memories, arg, 1, .I32)?
      decode.I64Load(arg) => stack = validate_load(stack, frames, m.memories, arg, 3, .I64)?
      decode.I64Load8U(arg) => stack = validate_load(stack, frames, m.memories, arg, 0, .I64)?
      decode.I64Load8S(arg) => stack = validate_load(stack, frames, m.memories, arg, 0, .I64)?
      decode.I64Load16U(arg) => stack = validate_load(stack, frames, m.memories, arg, 1, .I64)?
      decode.I64Load16S(arg) => stack = validate_load(stack, frames, m.memories, arg, 1, .I64)?
      decode.I64Load32U(arg) => stack = validate_load(stack, frames, m.memories, arg, 2, .I64)?
      decode.I64Load32S(arg) => stack = validate_load(stack, frames, m.memories, arg, 2, .I64)?
      decode.F32Load(arg) => stack = validate_load(stack, frames, m.memories, arg, 2, .F32)?
      decode.F64Load(arg) => stack = validate_load(stack, frames, m.memories, arg, 3, .F64)?
      decode.I32Store(arg) => stack = validate_store(stack, frames, m.memories, arg, 2, .I32)?
      decode.I32Store8(arg) => stack = validate_store(stack, frames, m.memories, arg, 0, .I32)?
      decode.I32Store16(arg) => stack = validate_store(stack, frames, m.memories, arg, 1, .I32)?
      decode.I64Store(arg) => stack = validate_store(stack, frames, m.memories, arg, 3, .I64)?
      decode.I64Store8(arg) => stack = validate_store(stack, frames, m.memories, arg, 0, .I64)?
      decode.I64Store16(arg) => stack = validate_store(stack, frames, m.memories, arg, 1, .I64)?
      decode.I64Store32(arg) => stack = validate_store(stack, frames, m.memories, arg, 2, .I64)?
      decode.F32Store(arg) => stack = validate_store(stack, frames, m.memories, arg, 2, .F32)?
      decode.F64Store(arg) => stack = validate_store(stack, frames, m.memories, arg, 3, .F64)?
      decode.I32Add => stack = binop(stack, frames, .I32, .I32)?
      decode.I32Sub => stack = binop(stack, frames, .I32, .I32)?
      decode.I32Mul => stack = binop(stack, frames, .I32, .I32)?
      decode.I32DivS => stack = binop(stack, frames, .I32, .I32)?
      decode.I32DivU => stack = binop(stack, frames, .I32, .I32)?
      decode.I32RemS => stack = binop(stack, frames, .I32, .I32)?
      decode.I32RemU => stack = binop(stack, frames, .I32, .I32)?
      decode.I32And => stack = binop(stack, frames, .I32, .I32)?
      decode.I32Or => stack = binop(stack, frames, .I32, .I32)?
      decode.I32Xor => stack = binop(stack, frames, .I32, .I32)?
      decode.I32Shl => stack = binop(stack, frames, .I32, .I32)?
      decode.I32ShrS => stack = binop(stack, frames, .I32, .I32)?
      decode.I32ShrU => stack = binop(stack, frames, .I32, .I32)?
      decode.I32Eq => stack = cmpop(stack, frames, .I32)?
      decode.I32Ne => stack = cmpop(stack, frames, .I32)?
      decode.I32LtS => stack = cmpop(stack, frames, .I32)?
      decode.I32LtU => stack = cmpop(stack, frames, .I32)?
      decode.I32GtS => stack = cmpop(stack, frames, .I32)?
      decode.I32GtU => stack = cmpop(stack, frames, .I32)?
      decode.I32LeS => stack = cmpop(stack, frames, .I32)?
      decode.I32LeU => stack = cmpop(stack, frames, .I32)?
      decode.I32GeS => stack = cmpop(stack, frames, .I32)?
      decode.I32GeU => stack = cmpop(stack, frames, .I32)?
      decode.I32Eqz => stack = unop(stack, frames, .I32, .I32)?
      decode.I64Add => stack = binop(stack, frames, .I64, .I64)?
      decode.I64Sub => stack = binop(stack, frames, .I64, .I64)?
      decode.I64Mul => stack = binop(stack, frames, .I64, .I64)?
      decode.I64DivS => stack = binop(stack, frames, .I64, .I64)?
      decode.I64DivU => stack = binop(stack, frames, .I64, .I64)?
      decode.I64RemS => stack = binop(stack, frames, .I64, .I64)?
      decode.I64RemU => stack = binop(stack, frames, .I64, .I64)?
      decode.I64And => stack = binop(stack, frames, .I64, .I64)?
      decode.I64Or => stack = binop(stack, frames, .I64, .I64)?
      decode.I64Xor => stack = binop(stack, frames, .I64, .I64)?
      decode.I64Shl => stack = binop(stack, frames, .I64, .I64)?
      decode.I64ShrS => stack = binop(stack, frames, .I64, .I64)?
      decode.I64ShrU => stack = binop(stack, frames, .I64, .I64)?
      decode.I64Eq => stack = cmpop(stack, frames, .I64)?
      decode.I64Ne => stack = cmpop(stack, frames, .I64)?
      decode.I64LtS => stack = cmpop(stack, frames, .I64)?
      decode.I64LtU => stack = cmpop(stack, frames, .I64)?
      decode.I64GtS => stack = cmpop(stack, frames, .I64)?
      decode.I64GtU => stack = cmpop(stack, frames, .I64)?
      decode.I64LeS => stack = cmpop(stack, frames, .I64)?
      decode.I64LeU => stack = cmpop(stack, frames, .I64)?
      decode.I64GeS => stack = cmpop(stack, frames, .I64)?
      decode.I64GeU => stack = cmpop(stack, frames, .I64)?
      decode.I64Eqz => stack = unop(stack, frames, .I64, .I32)?
      decode.F32Add => stack = binop(stack, frames, .F32, .F32)?
      decode.F32Sub => stack = binop(stack, frames, .F32, .F32)?
      decode.F32Mul => stack = binop(stack, frames, .F32, .F32)?
      decode.F32Div => stack = binop(stack, frames, .F32, .F32)?
      decode.F32Min => stack = binop(stack, frames, .F32, .F32)?
      decode.F32Max => stack = binop(stack, frames, .F32, .F32)?
      decode.F32Abs => stack = unop(stack, frames, .F32, .F32)?
      decode.F32Neg => stack = unop(stack, frames, .F32, .F32)?
      decode.F64Add => stack = binop(stack, frames, .F64, .F64)?
      decode.F64Sub => stack = binop(stack, frames, .F64, .F64)?
      decode.F64Mul => stack = binop(stack, frames, .F64, .F64)?
      decode.F64Div => stack = binop(stack, frames, .F64, .F64)?
      decode.F64Min => stack = binop(stack, frames, .F64, .F64)?
      decode.F64Max => stack = binop(stack, frames, .F64, .F64)?
      decode.F64Abs => stack = unop(stack, frames, .F64, .F64)?
      decode.F64Neg => stack = unop(stack, frames, .F64, .F64)?
      decode.I32WrapI64 => stack = unop(stack, frames, .I64, .I32)?
      decode.I32TruncF32S => stack = unop(stack, frames, .F32, .I32)?
      decode.I32TruncF32U => stack = unop(stack, frames, .F32, .I32)?
      decode.I32TruncF64S => stack = unop(stack, frames, .F64, .I32)?
      decode.I32TruncF64U => stack = unop(stack, frames, .F64, .I32)?
      decode.I64ExtendI32S => stack = unop(stack, frames, .I32, .I64)?
      decode.I64ExtendI32U => stack = unop(stack, frames, .I32, .I64)?
      decode.I64TruncF32S => stack = unop(stack, frames, .F32, .I64)?
      decode.I64TruncF32U => stack = unop(stack, frames, .F32, .I64)?
      decode.I64TruncF64S => stack = unop(stack, frames, .F64, .I64)?
      decode.I64TruncF64U => stack = unop(stack, frames, .F64, .I64)?
      decode.F32ConvertI32S => stack = unop(stack, frames, .I32, .F32)?
      decode.F32ConvertI32U => stack = unop(stack, frames, .I32, .F32)?
      decode.F32ConvertI64S => stack = unop(stack, frames, .I64, .F32)?
      decode.F32ConvertI64U => stack = unop(stack, frames, .I64, .F32)?
      decode.F64ConvertI32S => stack = unop(stack, frames, .I32, .F64)?
      decode.F64ConvertI32U => stack = unop(stack, frames, .I32, .F64)?
      decode.F64ConvertI64S => stack = unop(stack, frames, .I64, .F64)?
      decode.F64ConvertI64U => stack = unop(stack, frames, .I64, .F64)?
      decode.F32DemoteF64 => stack = unop(stack, frames, .F64, .F32)?
      decode.F64PromoteF32 => stack = unop(stack, frames, .F32, .F64)?
      decode.I32ReinterpretF32 => stack = unop(stack, frames, .F32, .I32)?
      decode.F32ReinterpretI32 => stack = unop(stack, frames, .I32, .F32)?
      decode.I64ReinterpretF64 => stack = unop(stack, frames, .F64, .I64)?
      decode.F64ReinterpretI64 => stack = unop(stack, frames, .I64, .F64)?
      decode.I32Extend8S => stack = unop(stack, frames, .I32, .I32)?
      decode.I32Extend16S => stack = unop(stack, frames, .I32, .I32)?
      decode.I64Extend8S => stack = unop(stack, frames, .I64, .I64)?
      decode.I64Extend16S => stack = unop(stack, frames, .I64, .I64)?
      decode.I64Extend32S => stack = unop(stack, frames, .I64, .I64)?
      decode.MemorySize => {
        return Err(MemoryIndex(0)) when m.memories.is_empty()
        stack = push(stack, Known(.I32))
      }
      decode.MemoryGrow => {
        return Err(MemoryIndex(0)) when m.memories.is_empty()
        stack = pop_expect(stack, frames, .I32)?
        stack = push(stack, Known(.I32))
      }
    }

    pc = pc + 1
  }

  return Err(MissingEnd) when ! frames.is_empty()

  Ok(())
}

pure validate_load(
  st: List[StackVal],
  frames: List[ControlFrame],
  memories: List[decode.Memory],
  arg: decode.MemArg,
  max_align: Int,
  result: decode.ValType,
) -> Result[List[StackVal], ValidateError] {
  return Err(BadAlignment(arg.align)) when arg.align < 0 or arg.align > max_align
  return Err(MemoryIndex(0)) when memories.is_empty()
  unop(st, frames, .I32, result)
}

pure validate_store(
  st: List[StackVal],
  frames: List[ControlFrame],
  memories: List[decode.Memory],
  arg: decode.MemArg,
  max_align: Int,
  value: decode.ValType,
) -> Result[List[StackVal], ValidateError] {
  return Err(BadAlignment(arg.align)) when arg.align < 0 or arg.align > max_align
  return Err(MemoryIndex(0)) when memories.is_empty()
  let address = pop_expect(st, frames, value)?
  pop_expect(address, frames, .I32)
}

pure binop(
  st: List[StackVal],
  frames: List[ControlFrame],
  inp: decode.ValType,
  out: decode.ValType,
) -> Result[List[StackVal], ValidateError] {
  let a = pop_expect(st, frames, inp)?
  let b = pop_expect(a, frames, inp)?
  Ok(push(b, Known(out)))
}

pure cmpop(
  st: List[StackVal],
  frames: List[ControlFrame],
  inp: decode.ValType,
) -> Result[List[StackVal], ValidateError] {
  let a = pop_expect(st, frames, inp)?
  let b = pop_expect(a, frames, inp)?
  Ok(push(b, Known(.I32)))
}

pure unop(
  st: List[StackVal],
  frames: List[ControlFrame],
  inp: decode.ValType,
  out: decode.ValType,
) -> Result[List[StackVal], ValidateError] {
  let a = pop_expect(st, frames, inp)?
  Ok(push(a, Known(out)))
}
