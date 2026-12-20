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

## Frame for a structured control transfer.
export type Frame = {result: decode.BlockType, height: Int, unreachable: Bool}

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

  if m.memories.len() > 1 {
    return Err(BadMemoryLimit)
  }

  var j: Int = 0
  while j < m.memories.len() {
    if m.memories[j].flags == 1 and m.memories[j].min > m.memories[j].max {
      return Err(BadMemoryLimit)
    }

    if m.memories[j].min > 65536 {
      return Err(BadMemoryLimit)
    }

    j = j + 1
  }

  var k: Int = 0
  while k < m.exports.len() {
    let e = m.exports[k]
    match e.kind {
      decode.Func => if e.index < 0 or e.index >= m.bodies.len() { return Err(BadExportIndex(e.index)) }
      decode.Mem => if e.index < 0 or e.index >= m.memories.len() { return Err(BadExportIndex(e.index)) }
      else => if e.index < 0 { return Err(BadExportIndex(e.index)) }
    }

    var q: Int = 0
    while q < k {
      if m.exports[q].name == e.name {
        return Err(DuplicateExport(e.name))
      }

      q = q + 1
    }

    k = k + 1
  }

  var f: Int = 0
  while f < m.bodies.len() {
    validate_body(m, f)?
    f = f + 1
  }

  Ok(())
}

pure local_count(m: decode.WasmModule, func: Int) -> Int {
  let ti = m.func_types[func]
  m.types[ti].params.len() + m.bodies[func].locals.len()
}

pure push(st: List[StackVal], v: StackVal) -> List[StackVal] {
  st + [v]
}

pure pop_expect(st: List[StackVal], want: decode.ValType) -> Result[List[StackVal], ValidateError] {
  if st.len() == 0 {
    return Err(StackUnderflow)
  }

  let last: StackVal = st[st.len() - 1]
  match last {
    Unknown => Ok(drop_last(st))
    Known(t) => if t == want { Ok(drop_last(st)) } else { Err(StackTypeMismatch) }
  }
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

pure drop_last_frames(fr: List[Frame]) -> List[Frame] {
  var out: List[Frame] = []
  var i: Int = 0
  while i < fr.len() - 1 {
    out = out + [fr[i]]
    i = i + 1
  }

  out
}

pure pop_any(st: List[StackVal]) -> Result[List[StackVal], ValidateError] {
  if st.len() == 0 { Err(StackUnderflow) } else { Ok(drop_last(st)) }
}

pure expect_any(st: List[StackVal], want: decode.ValType) -> Bool {
  if st.len() == 0 { return false }
  match st[st.len() - 1] {
    Unknown => true
    Known(t) => t == want
  }
}

pure block_result(bt: decode.BlockType) -> List[decode.ValType] {
  match bt {
    decode.Empty => []
    decode.Val(t) => [t]
  }
}

pure validate_body(m: decode.WasmModule, func: Int) -> Result[Unit, ValidateError] {
  let ti = m.func_types[func]
  let ft = m.types[ti]
  let body = m.bodies[func]
  var stack: List[StackVal] = []
  var frames: List[Frame] = []
  var pc: Int = 0
  var depth: Int = 0
  while pc < body.instrs.len() {
    let ins = body.instrs[pc]
    match ins {
      decode.Unreachable => stack = []
      decode.Nop => {}
      decode.Block(bt) => frames = frames + [{result: bt, height: stack.len(), unreachable: false}]
      decode.Loop(bt) => frames = frames + [{result: bt, height: stack.len(), unreachable: false}]
      decode.If(bt) => {
        stack = pop_expect(stack, decode.I32)?
        frames = frames + [{result: bt, height: stack.len(), unreachable: false}]
      }
      decode.Else => {
        if frames.len() == 0 { return Err(UnbalancedBlock) }
        let f: Frame = frames[frames.len() - 1]
        # Reset stack to frame height; result type is checked on End.
        var trimmed: List[StackVal] = []
        var t: Int = 0
        while t < f.height {
          trimmed = trimmed + [stack[t]]
          t = t + 1
        }

        stack = trimmed
        frames = drop_last_frames(frames)
        frames = frames + [{result: f.result, height: f.height, unreachable: false}]
      }
      decode.End => {
        if frames.len() == 0 {
          # Function end: check the result stack.
          let want = ft.results
          if stack.len() != want.len() {
            return Err(StackTypeMismatch)
          }

          var r: Int = 0
          while r < want.len() {
            if ! expect_any(stack, want[r]) { return Err(StackTypeMismatch) }
            r = r + 1
          }

          depth = depth + 1
          break
        }

        let f: Frame = frames[frames.len() - 1]
        let results = block_result(f.result)
        if stack.len() < f.height + results.len() {
          return Err(StackUnderflow)
        }

        var s: Int = 0
        while s < results.len() {
          let idx: Int = stack.len() - results.len() + s
          if ! expect_any_at(stack, idx, results[s]) { return Err(StackTypeMismatch) }
          s = s + 1
        }

        var trimmed: List[StackVal] = []
        var t: Int = 0
        while t < f.height {
          trimmed = trimmed + [stack[t]]
          t = t + 1
        }

        stack = trimmed
        for rv in results {
          stack = push(stack, Known(rv))
        }

        frames = drop_last_frames(frames)
        depth = depth + 1
      }
      decode.Br(d) => {
        let depth: Int = d
        if depth < 0 or depth >= frames.len() { return Err(BrIndex(depth)) }
        let target: Int = frames.len() - 1 - depth
        let f: Frame = frames[target]
        let results = block_result(f.result)
        if stack.len() < f.height + results.len() { return Err(StackUnderflow) }
        stack = []
      }
      decode.BrIf(d) => {
        stack = pop_expect(stack, decode.I32)?
        let depth: Int = d
        if depth < 0 or depth >= frames.len() { return Err(BrIndex(depth)) }
      }
      decode.Return => {
        # Function return: stack must provide the declared results.
        if stack.len() < ft.results.len() { return Err(StackUnderflow) }

        stack = []
      }
      decode.Call(idx) => {
        if idx < 0 or idx >= m.func_types.len() { return Err(CallIndex(idx)) }
        let call_idx: Int = idx
        let cft = m.types[m.func_types[call_idx]]
        var a: Int = cft.params.len() - 1
        while a >= 0 {
          stack = pop_expect(stack, cft.params[a])?
          a = a - 1
        }

        for rt in cft.results {
          stack = push(stack, Known(rt))
        }
      }
      decode.Drop => stack = pop_any(stack)?
      decode.Select => {
        stack = pop_expect(stack, decode.I32)?
        stack = pop_any(stack)?
        stack = pop_any(stack)?
        stack = push(stack, Unknown)
      }
      decode.LocalGet(idx) => {
        let local_idx: Int = idx
        if local_idx < 0 or local_idx >= local_count(m, func) { return Err(LocalIndex(local_idx)) }
        stack = push(stack, Unknown)
      }
      decode.LocalSet(idx) => {
        let local_idx: Int = idx
        if local_idx < 0 or local_idx >= local_count(m, func) { return Err(LocalIndex(local_idx)) }
        stack = pop_any(stack)?
      }
      decode.LocalTee(idx) => {
        let local_idx: Int = idx
        if local_idx < 0 or local_idx >= local_count(m, func) { return Err(LocalIndex(local_idx)) }
      }
      decode.GlobalGet(_) => return Err(Unsupported(35))
      decode.GlobalSet(_) => return Err(Unsupported(36))
      decode.I32Const(_) => stack = push(stack, Known(decode.I32))
      decode.I64Const(_) => stack = push(stack, Known(decode.I64))
      decode.F32Const(_) => stack = push(stack, Known(decode.F32))
      decode.F64Const(_) => stack = push(stack, Known(decode.F64))
      decode.I32Load(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I32))
      }
      decode.I32Load8U(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I32))
      }
      decode.I32Load8S(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I32))
      }
      decode.I32Load16U(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I32))
      }
      decode.I32Load16S(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I32))
      }
      decode.I64Load(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I64))
      }
      decode.I64Load8U(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I64))
      }
      decode.I64Load8S(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I64))
      }
      decode.I64Load16U(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I64))
      }
      decode.I64Load16S(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I64))
      }
      decode.I64Load32U(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I64))
      }
      decode.I64Load32S(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I64))
      }
      decode.F32Load(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.F32))
      }
      decode.F64Load(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.F64))
      }
      decode.I32Store(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = pop_expect(stack, decode.I32)?
      }
      decode.I32Store8(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = pop_expect(stack, decode.I32)?
      }
      decode.I32Store16(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = pop_expect(stack, decode.I32)?
      }
      decode.I64Store(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = pop_expect(stack, decode.I64)?
      }
      decode.I64Store8(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = pop_expect(stack, decode.I32)?
      }
      decode.I64Store16(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = pop_expect(stack, decode.I32)?
      }
      decode.I64Store32(_) => {
        stack = pop_expect(stack, decode.I32)?
        stack = pop_expect(stack, decode.I32)?
      }
      decode.F32Store(_) => {
        stack = pop_expect(stack, decode.F32)?
        stack = pop_expect(stack, decode.I32)?
      }
      decode.F64Store(_) => {
        stack = pop_expect(stack, decode.F64)?
        stack = pop_expect(stack, decode.I32)?
      }
      decode.I32Add => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32Sub => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32Mul => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32DivS => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32DivU => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32RemS => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32RemU => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32And => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32Or => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32Xor => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32Shl => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32ShrS => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32ShrU => stack = binop(stack, decode.I32, decode.I32)?
      decode.I32Eq => stack = cmpop(stack, decode.I32)?
      decode.I32Ne => stack = cmpop(stack, decode.I32)?
      decode.I32LtS => stack = cmpop(stack, decode.I32)?
      decode.I32LtU => stack = cmpop(stack, decode.I32)?
      decode.I32GtS => stack = cmpop(stack, decode.I32)?
      decode.I32GtU => stack = cmpop(stack, decode.I32)?
      decode.I32LeS => stack = cmpop(stack, decode.I32)?
      decode.I32LeU => stack = cmpop(stack, decode.I32)?
      decode.I32GeS => stack = cmpop(stack, decode.I32)?
      decode.I32GeU => stack = cmpop(stack, decode.I32)?
      decode.I32Eqz => stack = unop(stack, decode.I32, decode.I32)?
      decode.I64Add => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64Sub => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64Mul => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64DivS => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64DivU => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64RemS => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64RemU => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64And => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64Or => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64Xor => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64Shl => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64ShrS => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64ShrU => stack = binop(stack, decode.I64, decode.I64)?
      decode.I64Eq => stack = cmpop(stack, decode.I64)?
      decode.I64Ne => stack = cmpop(stack, decode.I64)?
      decode.I64LtS => stack = cmpop(stack, decode.I64)?
      decode.I64LtU => stack = cmpop(stack, decode.I64)?
      decode.I64GtS => stack = cmpop(stack, decode.I64)?
      decode.I64GtU => stack = cmpop(stack, decode.I64)?
      decode.I64LeS => stack = cmpop(stack, decode.I64)?
      decode.I64LeU => stack = cmpop(stack, decode.I64)?
      decode.I64GeS => stack = cmpop(stack, decode.I64)?
      decode.I64GeU => stack = cmpop(stack, decode.I64)?
      decode.I64Eqz => stack = unop(stack, decode.I64, decode.I32)?
      decode.F32Add => stack = binop(stack, decode.F32, decode.F32)?
      decode.F32Sub => stack = binop(stack, decode.F32, decode.F32)?
      decode.F32Mul => stack = binop(stack, decode.F32, decode.F32)?
      decode.F32Div => stack = binop(stack, decode.F32, decode.F32)?
      decode.F32Min => stack = binop(stack, decode.F32, decode.F32)?
      decode.F32Max => stack = binop(stack, decode.F32, decode.F32)?
      decode.F32Abs => stack = unop(stack, decode.F32, decode.F32)?
      decode.F32Neg => stack = unop(stack, decode.F32, decode.F32)?
      decode.F64Add => stack = binop(stack, decode.F64, decode.F64)?
      decode.F64Sub => stack = binop(stack, decode.F64, decode.F64)?
      decode.F64Mul => stack = binop(stack, decode.F64, decode.F64)?
      decode.F64Div => stack = binop(stack, decode.F64, decode.F64)?
      decode.F64Min => stack = binop(stack, decode.F64, decode.F64)?
      decode.F64Max => stack = binop(stack, decode.F64, decode.F64)?
      decode.F64Abs => stack = unop(stack, decode.F64, decode.F64)?
      decode.F64Neg => stack = unop(stack, decode.F64, decode.F64)?
      decode.I32WrapI64 => stack = unop(stack, decode.I64, decode.I32)?
      decode.I32TruncF32S => stack = unop(stack, decode.F32, decode.I32)?
      decode.I32TruncF32U => stack = unop(stack, decode.F32, decode.I32)?
      decode.I32TruncF64S => stack = unop(stack, decode.F64, decode.I32)?
      decode.I32TruncF64U => stack = unop(stack, decode.F64, decode.I32)?
      decode.I64ExtendI32S => stack = unop(stack, decode.I32, decode.I64)?
      decode.I64ExtendI32U => stack = unop(stack, decode.I32, decode.I64)?
      decode.I64TruncF32S => stack = unop(stack, decode.F32, decode.I64)?
      decode.I64TruncF32U => stack = unop(stack, decode.F32, decode.I64)?
      decode.I64TruncF64S => stack = unop(stack, decode.F64, decode.I64)?
      decode.I64TruncF64U => stack = unop(stack, decode.F64, decode.I64)?
      decode.F32ConvertI32S => stack = unop(stack, decode.I32, decode.F32)?
      decode.F32ConvertI32U => stack = unop(stack, decode.I32, decode.F32)?
      decode.F32ConvertI64S => stack = unop(stack, decode.I64, decode.F32)?
      decode.F32ConvertI64U => stack = unop(stack, decode.I64, decode.F32)?
      decode.F64ConvertI32S => stack = unop(stack, decode.I32, decode.F64)?
      decode.F64ConvertI32U => stack = unop(stack, decode.I32, decode.F64)?
      decode.F64ConvertI64S => stack = unop(stack, decode.I64, decode.F64)?
      decode.F64ConvertI64U => stack = unop(stack, decode.I64, decode.F64)?
      decode.F32DemoteF64 => stack = unop(stack, decode.F64, decode.F32)?
      decode.F64PromoteF32 => stack = unop(stack, decode.F32, decode.F64)?
      decode.I32ReinterpretF32 => stack = unop(stack, decode.F32, decode.I32)?
      decode.F32ReinterpretI32 => stack = unop(stack, decode.I32, decode.F32)?
      decode.I64ReinterpretF64 => stack = unop(stack, decode.F64, decode.I64)?
      decode.F64ReinterpretI64 => stack = unop(stack, decode.I64, decode.F64)?
      decode.I32Extend8S => stack = unop(stack, decode.I32, decode.I32)?
      decode.I32Extend16S => stack = unop(stack, decode.I32, decode.I32)?
      decode.I64Extend8S => stack = unop(stack, decode.I64, decode.I64)?
      decode.I64Extend16S => stack = unop(stack, decode.I64, decode.I64)?
      decode.I64Extend32S => stack = unop(stack, decode.I64, decode.I64)?
      decode.MemorySize => {
        if m.memories.len() == 0 { return Err(MemoryIndex(0)) }
        stack = push(stack, Known(decode.I32))
      }
      decode.MemoryGrow => {
        if m.memories.len() == 0 { return Err(MemoryIndex(0)) }
        stack = pop_expect(stack, decode.I32)?
        stack = push(stack, Known(decode.I32))
      }
    }

    pc = pc + 1
  }

  if frames.len() != 0 {
    return Err(MissingEnd)
  }

  if depth == 0 {
    return Err(MissingEnd)
  }

  Ok(())
}

pure expect_any_at(st: List[StackVal], idx: Int, want: decode.ValType) -> Bool {
  if idx < 0 or idx >= st.len() { return false }
  match st[idx] {
    Unknown => true
    Known(t) => t == want
  }
}

pure binop(st: List[StackVal], inp: decode.ValType, out: decode.ValType) -> Result[List[StackVal], ValidateError] {
  let a = pop_expect(st, inp)?
  let b = pop_expect(a, inp)?
  Ok(push(b, Known(out)))
}

pure cmpop(st: List[StackVal], inp: decode.ValType) -> Result[List[StackVal], ValidateError] {
  let a = pop_expect(st, inp)?
  let b = pop_expect(a, inp)?
  Ok(push(b, Known(decode.I32)))
}

pure unop(st: List[StackVal], inp: decode.ValType, out: decode.ValType) -> Result[List[StackVal], ValidateError] {
  let a = pop_expect(st, inp)?
  Ok(push(a, Known(out)))
}
