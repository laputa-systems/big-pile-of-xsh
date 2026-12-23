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
    BadOffset(Int),
    UnbalancedBlock,
    MissingEnd,
    Unsupported(Int),
    MemoryIndex(Int),
    GlobalIndex(Int),
    BadMemoryLimit,
    BadExportIndex(Int),
    DuplicateExport(Str),
    MultipleMemories,
    TableIndex(Int),
    BadTableLimit,
    GlobalImmutable(Int),
    NotConstant,
    BadStart(Int),
    DataIndex(Int),
    ElementIndex(Int),
    MissingDataCount,
}

## Stack entry: a concrete value type or Unknown (any).
export enum StackVal { Known(decode.ValType), Unknown }

## Legacy frame shape retained for API compatibility.
export type Frame = {result: decode.BlockType, height: Int, unreachable: Bool}

## Kind of a control frame on the validation stack.
export enum FrameKind { Func, Block, Loop, If }

## A control frame with the types it takes, its label types and its end result types.
export type ControlFrame = {
  frame: Frame,
  kind: FrameKind,
  start_types: List[decode.ValType],
  end_types: List[decode.ValType],
  label_types: List[decode.ValType],
  has_else: Bool,
}

## Result of popping one stack value.
export type StackPop = {stack: List[StackVal], val: StackVal}

# Limits of a memory or table: at most `cap`, and the minimum not above the maximum.
pure within_limits(flags: Int, min: Int, max: Int, cap: Int) -> Bool {
  min <= cap and (flags == 0 or (max <= cap and min <= max))
}

# A constant expression is one `const` instruction. The specification also allows
# `global.get` and integer arithmetic here; those are refused as unsupported.
# Only the first `visible` globals may be named.
pure check_constant(
  init: List[decode.Instr],
  globals: List[decode.GlobalDef],
  visible: Int,
  want: decode.ValType,
) -> Result[Unit, ValidateError] {
  var refused = -1
  var last: decode.ValType? = null
  for ins in init {
    match ins {
      decode.I32Const(_) => last = .I32
      decode.I64Const(_) => last = .I64
      decode.F32Const(_) => last = .F32
      decode.F64Const(_) => last = .F64
      decode.GlobalGet(idx) => {
        return Err(GlobalIndex(idx)) when idx >= visible
        return Err(NotConstant) when globals[idx].mutable
        refused = 35
      }
      decode.I32Add => refused = 106
      decode.I32Sub => refused = 107
      decode.I32Mul => refused = 108
      decode.I64Add => refused = 124
      decode.I64Sub => refused = 125
      decode.I64Mul => refused = 126
      else => return Err(NotConstant)
    }
  }

  return Err(Unsupported(refused)) when refused >= 0
  return Err(StackTypeMismatch) when init.len() != 1 or last != want

  Ok(())
}

# Checks everything outside function bodies that refers to an index or a constant.
pure validate_segments(m: decode.WasmModule) -> Result[Unit, ValidateError] {
  for i in range(m.globals.len()) {
    check_constant(m.globals[i].init, m.globals, i, m.globals[i].vt)
  }

  for element in m.elements {
    if element.mode == .Active {
      return Err(TableIndex(element.table)) when element.table >= m.tables.len()
      check_constant(element.offset, m.globals, m.globals.len(), .I32)
    }

    for func in element.funcs {
      return Err(CallIndex(func)) when func >= m.func_types.len()
    }
  }

  for segment in m.data {
    continue when segment.mode != .Active

    return Err(MemoryIndex(segment.memory)) when segment.memory >= m.memories.len()
    check_constant(segment.offset, m.globals, m.globals.len(), .I32)
  }

  if let func = m.start {
    return Err(CallIndex(func)) when func >= m.func_types.len()
    let ft = m.types[m.func_types[func]]
    return Err(BadStart(func)) unless ft.params.is_empty() and ft.results.is_empty()
  }

  Ok(())
}

pure validate_exports(m: decode.WasmModule) -> Result[Unit, ValidateError] {
  var names: Set[Str] = set.empty()
  for e in m.exports {
    let count = match e.kind {
      decode.Func => m.bodies.len(),
      decode.Table => m.tables.len(),
      decode.Mem => m.memories.len(),
      decode.Global => m.globals.len(),
    }
    return Err(BadExportIndex(e.index)) when e.index < 0 or e.index >= count
    return Err(DuplicateExport(e.name)) when e.name in names

    names = names.add(e.name)
  }

  Ok(())
}

## Validates a decoded module structurally.
export pure validate_module(m: decode.WasmModule) -> Result[Unit, ValidateError] {
  for index in m.func_types {
    return Err(FuncTypeIndex(index)) when index < 0 or index >= m.types.len()
  }

  if m.func_types.len() != m.bodies.len() {
    return Err(BodyCount(m.func_types.len(), m.bodies.len()))
  }

  for memory in m.memories {
    return Err(BadMemoryLimit) unless within_limits(memory.flags, memory.min, memory.max, 65536)
  }

  return Err(MultipleMemories) when m.memories.len() > 1

  for table in m.tables {
    return Err(BadTableLimit) unless within_limits(table.flags, table.min, table.max, 4294967295)
  }

  validate_exports(m)
  validate_segments(m)
  var f: Int = 0
  while f < m.bodies.len() {
    validate_body(m, f)
    f = f + 1
  }

  Ok(())
}

## The unsupported feature behind a validation error, or null when the module is invalid.
export pure unsupported(e: ValidateError) -> Str? {
  match e {
    Unsupported(_) => "constant expressions other than one const"
    MultipleMemories => "multiple memories"
    else => null
  }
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
  st[..st.len() - 1]
}

pure trim_to(st: List[StackVal], height: Int) -> List[StackVal] {
  if st.len() <= height { st } else { st[..height] }
}

pure drop_last_frames(fr: List[ControlFrame]) -> List[ControlFrame] {
  fr[..fr.len() - 1]
}

pure new_frame(kind: FrameKind, bt: decode.BlockType, signature: decode.FuncType, height: Int) -> ControlFrame {
  {
    frame: {result: bt, height: height, unreachable: false},
    kind: kind,
    start_types: signature.params,
    end_types: signature.results,
    # A branch to a loop starts it again.
    label_types: if kind == .Loop { signature.params } else { signature.results },
    has_else: false,
  }
}

pure with_unreachable(f: ControlFrame) -> ControlFrame {
  {
    frame: {result: f.frame.result, height: f.frame.height, unreachable: true},
    kind: f.kind,
    start_types: f.start_types,
    end_types: f.end_types,
    label_types: f.label_types,
    has_else: f.has_else,
  }
}

pure with_else(f: ControlFrame) -> ControlFrame {
  {
    frame: {result: f.frame.result, height: f.frame.height, unreachable: false},
    kind: f.kind,
    start_types: f.start_types,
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

# The values a block takes and leaves.
pure block_signature(m: decode.WasmModule, bt: decode.BlockType) -> Result[decode.FuncType, ValidateError] {
  match bt {
    decode.Empty => Ok({params: [], results: []})
    decode.Val(t) => Ok({params: [], results: [t]})
    decode.Type(index) => if index < m.types.len() { Ok(m.types[index]) } else { Err(TypeIndex(index)) }
  }
}

pure select_type(a: StackVal, b: StackVal) -> Result[StackVal, ValidateError] {
  match a {
    Known(ta) => {
      match b {
        Known(tb) => if ta == tb { Ok(a) } else { Err(StackTypeMismatch) }
        Unknown => Ok(a)
      }
    }
    Unknown => Ok(b)
  }
}

pure validate_body(m: decode.WasmModule, func: Int) -> Result[Unit, ValidateError] {
  let ti = m.func_types[func]
  let ft = m.types[ti]
  let body = m.bodies[func]
  var stack: List[StackVal] = []
  var frames: List[ControlFrame] = [new_frame(.Func, .Empty, {params: [], results: ft.results}, 0)]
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
        let signature = block_signature(m, bt)?
        stack = pop_vals(stack, frames, signature.params)?
        frames = frames + [new_frame(.Block, bt, signature, stack.len())]
        stack = push_vals(stack, signature.params)
      }
      decode.Loop(bt) => {
        let signature = block_signature(m, bt)?
        stack = pop_vals(stack, frames, signature.params)?
        frames = frames + [new_frame(.Loop, bt, signature, stack.len())]
        stack = push_vals(stack, signature.params)
      }
      decode.If(bt) => {
        stack = pop_expect(stack, frames, .I32)?
        let signature = block_signature(m, bt)?
        stack = pop_vals(stack, frames, signature.params)?
        frames = frames + [new_frame(.If, bt, signature, stack.len())]
        stack = push_vals(stack, signature.params)
      }
      decode.Else => {
        return Err(UnbalancedBlock) when frames.is_empty()
        let f: ControlFrame = frames[-1]
        return Err(UnbalancedBlock) unless f.kind == .If and ! f.has_else
        stack = pop_vals(stack, frames, f.end_types)?
        return Err(StackTypeMismatch) when stack.len() != f.frame.height
        stack = trim_to(stack, f.frame.height)
        stack = push_vals(stack, f.start_types)
        frames = drop_last_frames(frames) + [with_else(f)]
      }
      decode.End => {
        return Err(UnbalancedBlock) when frames.is_empty()
        let f: ControlFrame = frames[-1]
        stack = pop_vals(stack, frames, f.end_types)?
        return Err(StackTypeMismatch) when stack.len() != f.frame.height
        # Without `else` the values pass through.
        return Err(StackUnderflow) when f.kind == .If and ! f.has_else and f.start_types != f.end_types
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
      decode.BrTable(targets, default) => {
        stack = pop_expect(stack, frames, .I32)?
        return Err(BrIndex(default)) when default >= frames.len()
        let arity = frames[frames.len() - 1 - default].label_types.len()
        for d in targets {
          return Err(BrIndex(d)) when d < 0 or d >= frames.len()
          let labels = frames[frames.len() - 1 - d].label_types
          return Err(StackTypeMismatch) when labels.len() != arity
          let _ = pop_vals(stack, frames, labels)?
        }

        let labels = frames[frames.len() - 1 - default].label_types
        let _ = pop_vals(stack, frames, labels)?
        let top: ControlFrame = frames[-1]
        stack = trim_to(stack, top.frame.height)
        frames = drop_last_frames(frames) + [with_unreachable(top)]
      }
      decode.Return => {
        stack = pop_vals(stack, frames, ft.results)?
        let top: ControlFrame = frames[-1]
        stack = trim_to(stack, top.frame.height)
        frames = drop_last_frames(frames) + [with_unreachable(top)]
      }
      decode.Call(idx) => {
        return Err(CallIndex(idx)) when idx < 0 or idx >= m.func_types.len()
        let cft = m.types[m.func_types[idx]]
        stack = pop_vals(stack, frames, cft.params)?
        stack = push_vals(stack, cft.results)
      }
      decode.CallIndirect(type_index, table) => {
        return Err(TableIndex(table)) when table >= m.tables.len()
        return Err(TypeIndex(type_index)) when type_index >= m.types.len()
        stack = pop_expect(stack, frames, .I32)?
        let cft = m.types[type_index]
        stack = pop_vals(stack, frames, cft.params)?
        stack = push_vals(stack, cft.results)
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
      decode.GlobalGet(idx) => {
        return Err(GlobalIndex(idx)) when idx >= m.globals.len()
        stack = push(stack, Known(m.globals[idx].vt))
      }
      decode.GlobalSet(idx) => {
        return Err(GlobalIndex(idx)) when idx >= m.globals.len()
        return Err(GlobalImmutable(idx)) unless m.globals[idx].mutable
        stack = pop_expect(stack, frames, m.globals[idx].vt)?
      }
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
      decode.I32Clz => stack = unop(stack, frames, .I32, .I32)?
      decode.I32Ctz => stack = unop(stack, frames, .I32, .I32)?
      decode.I32Popcnt => stack = unop(stack, frames, .I32, .I32)?
      decode.I32Rotl => stack = binop(stack, frames, .I32, .I32)?
      decode.I32Rotr => stack = binop(stack, frames, .I32, .I32)?
      decode.I64Clz => stack = unop(stack, frames, .I64, .I64)?
      decode.I64Ctz => stack = unop(stack, frames, .I64, .I64)?
      decode.I64Popcnt => stack = unop(stack, frames, .I64, .I64)?
      decode.I64Rotl => stack = binop(stack, frames, .I64, .I64)?
      decode.I64Rotr => stack = binop(stack, frames, .I64, .I64)?
      decode.F32Eq => stack = cmpop(stack, frames, .F32)?
      decode.F32Ne => stack = cmpop(stack, frames, .F32)?
      decode.F32Lt => stack = cmpop(stack, frames, .F32)?
      decode.F32Gt => stack = cmpop(stack, frames, .F32)?
      decode.F32Le => stack = cmpop(stack, frames, .F32)?
      decode.F32Ge => stack = cmpop(stack, frames, .F32)?
      decode.F64Eq => stack = cmpop(stack, frames, .F64)?
      decode.F64Ne => stack = cmpop(stack, frames, .F64)?
      decode.F64Lt => stack = cmpop(stack, frames, .F64)?
      decode.F64Gt => stack = cmpop(stack, frames, .F64)?
      decode.F64Le => stack = cmpop(stack, frames, .F64)?
      decode.F64Ge => stack = cmpop(stack, frames, .F64)?
      decode.F32Ceil => stack = unop(stack, frames, .F32, .F32)?
      decode.F32Floor => stack = unop(stack, frames, .F32, .F32)?
      decode.F32Trunc => stack = unop(stack, frames, .F32, .F32)?
      decode.F32Nearest => stack = unop(stack, frames, .F32, .F32)?
      decode.F32Sqrt => stack = unop(stack, frames, .F32, .F32)?
      decode.F32Copysign => stack = binop(stack, frames, .F32, .F32)?
      decode.F64Ceil => stack = unop(stack, frames, .F64, .F64)?
      decode.F64Floor => stack = unop(stack, frames, .F64, .F64)?
      decode.F64Trunc => stack = unop(stack, frames, .F64, .F64)?
      decode.F64Nearest => stack = unop(stack, frames, .F64, .F64)?
      decode.F64Sqrt => stack = unop(stack, frames, .F64, .F64)?
      decode.F64Copysign => stack = binop(stack, frames, .F64, .F64)?
      decode.I32TruncSatF32S => stack = unop(stack, frames, .F32, .I32)?
      decode.I32TruncSatF32U => stack = unop(stack, frames, .F32, .I32)?
      decode.I32TruncSatF64S => stack = unop(stack, frames, .F64, .I32)?
      decode.I32TruncSatF64U => stack = unop(stack, frames, .F64, .I32)?
      decode.I64TruncSatF32S => stack = unop(stack, frames, .F32, .I64)?
      decode.I64TruncSatF32U => stack = unop(stack, frames, .F32, .I64)?
      decode.I64TruncSatF64S => stack = unop(stack, frames, .F64, .I64)?
      decode.I64TruncSatF64U => stack = unop(stack, frames, .F64, .I64)?
      decode.MemoryInit(segment) => {
        return Err(MemoryIndex(0)) when m.memories.is_empty()
        return Err(MissingDataCount) unless m.has_data_count
        return Err(DataIndex(segment)) when segment >= m.data.len()
        stack = pop_vals(stack, frames, [.I32, .I32, .I32])?
      }
      decode.DataDrop(segment) => {
        return Err(MissingDataCount) unless m.has_data_count
        return Err(DataIndex(segment)) when segment >= m.data.len()
      }
      decode.MemoryCopy => {
        return Err(MemoryIndex(0)) when m.memories.is_empty()
        stack = pop_vals(stack, frames, [.I32, .I32, .I32])?
      }
      decode.MemoryFill => {
        return Err(MemoryIndex(0)) when m.memories.is_empty()
        stack = pop_vals(stack, frames, [.I32, .I32, .I32])?
      }
      decode.TableInit(segment, table) => {
        return Err(TableIndex(table)) when table >= m.tables.len()
        return Err(ElementIndex(segment)) when segment >= m.elements.len()
        stack = pop_vals(stack, frames, [.I32, .I32, .I32])?
      }
      decode.ElemDrop(segment) => return Err(ElementIndex(segment)) when segment >= m.elements.len()
      decode.TableCopy(to, from) => {
        return Err(TableIndex(to)) when to >= m.tables.len()
        return Err(TableIndex(from)) when from >= m.tables.len()
        stack = pop_vals(stack, frames, [.I32, .I32, .I32])?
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
  return Err(BadOffset(arg.offset)) when arg.offset < 0 or arg.offset > 4294967295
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
  return Err(BadOffset(arg.offset)) when arg.offset < 0 or arg.offset > 4294967295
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
