##! WebAssembly binary decoder for xwasm (scoped core).
##! Decodes the magic/version header and sections 1 (types), 3
##! (functions), 5 (memory), 7 (exports) and 10 (code). Unknown or
##! unsupported sections are rejected explicitly. All reads are
##! bounds-checked through leb and byte accessors.

use leb

## Decode failure kinds. `Truncated` and `Overflow` come from LEB128;
## structural failures are named separately.
export enum DecodeError {
    BadMagic,
    BadVersion(Int, Int, Int, Int),
    Truncated(Int),
    Overflow(Int),
    UnknownSection(Int),
    DuplicateSection(Int),
    OutOfOrder(Int),
    BadTypeForm(Int),
    BadValType(Int),
    BadLimits(Int),
    BadExportKind(Int),
    BadOpcode(Int),
    BadBlockType(Int),
    BadFuncIndex(Int),
    BadLocalIndex(Int),
    BadMemoryIndex(Int),
    BadName(Int),
    TooManyLocals(Int),
    SectionMismatch,
    TrailingBytes,
}

# WABT and V8 allow 50,000 declared locals in a function. The module total is
# this lane's own bound: a seven-byte body can declare 50,000 locals.
const MAX_FUNCTION_LOCALS = 50000
const MAX_MODULE_LOCALS = 1000000

## Value types in the scoped core.
export enum ValType {
    I32,
    I64,
    F32,
    F64,
}

## A function type: parameter and result value types.
export type FuncType = {params: List[ValType], results: List[ValType]}

## Export kinds in the scoped core.
export enum ExportKind {
    Func,
    Table,
    Mem,
    Global,
}

## An export entry.
export type Export = {name: Str, kind: ExportKind, index: Int}

## Memory limits: flags byte plus minimum (and maximum when flags & 1).
export type Memory = {flags: Int, min: Int, max: Int}

## Block type: empty, or a single value type.
export enum BlockType { Empty, Val(ValType) }

## Memory access immediate: alignment exponent and byte offset.
export type MemArg = {align: Int, offset: Int}

## One decoded instruction.
export enum Instr {
    Unreachable,
    Nop,
    Block(BlockType),
    Loop(BlockType),
    If(BlockType),
    Else,
    End,
    Br(Int),
    BrIf(Int),
    Return,
    Call(Int),
    Drop,
    Select,
    LocalGet(Int),
    LocalSet(Int),
    LocalTee(Int),
    GlobalGet(Int),
    GlobalSet(Int),
    I32Const(Int),
    I64Const(Int),
    F32Const(Int),
    F64Const(Int),
    I32Load(MemArg),
    I32Load8U(MemArg),
    I32Load8S(MemArg),
    I32Load16U(MemArg),
    I32Load16S(MemArg),
    I64Load(MemArg),
    I64Load8U(MemArg),
    I64Load8S(MemArg),
    I64Load16U(MemArg),
    I64Load16S(MemArg),
    I64Load32U(MemArg),
    I64Load32S(MemArg),
    F32Load(MemArg),
    F64Load(MemArg),
    I32Store(MemArg),
    I32Store8(MemArg),
    I32Store16(MemArg),
    I64Store(MemArg),
    I64Store8(MemArg),
    I64Store16(MemArg),
    I64Store32(MemArg),
    F32Store(MemArg),
    F64Store(MemArg),
    I32Add,
    I32Sub,
    I32Mul,
    I32DivS,
    I32DivU,
    I32RemS,
    I32RemU,
    I32And,
    I32Or,
    I32Xor,
    I32Shl,
    I32ShrS,
    I32ShrU,
    I32Eq,
    I32Ne,
    I32LtS,
    I32LtU,
    I32GtS,
    I32GtU,
    I32LeS,
    I32LeU,
    I32GeS,
    I32GeU,
    I64Add,
    I64Sub,
    I64Mul,
    I64DivS,
    I64DivU,
    I64RemS,
    I64RemU,
    I64And,
    I64Or,
    I64Xor,
    I64Shl,
    I64ShrS,
    I64ShrU,
    I64Eq,
    I64Ne,
    I64LtS,
    I64LtU,
    I64GtS,
    I64GtU,
    I64LeS,
    I64LeU,
    I64GeS,
    I64GeU,
    F32Add,
    F32Sub,
    F32Mul,
    F32Div,
    F32Min,
    F32Max,
    F32Abs,
    F32Neg,
    F64Add,
    F64Sub,
    F64Mul,
    F64Div,
    F64Min,
    F64Max,
    F64Abs,
    F64Neg,
    I32WrapI64,
    I32TruncF32S,
    I32TruncF32U,
    I32TruncF64S,
    I32TruncF64U,
    I64ExtendI32S,
    I64ExtendI32U,
    I64TruncF32S,
    I64TruncF32U,
    I64TruncF64S,
    I64TruncF64U,
    F32ConvertI32S,
    F32ConvertI32U,
    F32ConvertI64S,
    F32ConvertI64U,
    F64ConvertI32S,
    F64ConvertI32U,
    F64ConvertI64S,
    F64ConvertI64U,
    F32DemoteF64,
    F64PromoteF32,
    I32ReinterpretF32,
    F32ReinterpretI32,
    I64ReinterpretF64,
    F64ReinterpretI64,
    I32Eqz,
    I64Eqz,
    I32Extend8S,
    I32Extend16S,
    I64Extend8S,
    I64Extend16S,
    I64Extend32S,
    MemorySize,
    MemoryGrow,
}

## One decoded function body: expanded locals and instructions.
export type FuncBody = {locals: List[ValType], instrs: List[Instr]}

## A fully decoded module.
export type WasmModule = {
  types: List[FuncType],
  func_types: List[Int],
  memories: List[Memory],
  exports: List[Export],
  bodies: List[FuncBody],
}

## Named read results (XSH has no anonymous record types in signatures).
## LEB128 read result.
export type LebVal = {value: Int, next: Int}

## Value-type read result.
export type ValRead = {vt: ValType, next: Int}

## Name read result.
export type NameRead = {name: Str, next: Int}

## Vector of value types.
export type TypeVec = {vals: List[ValType], next: Int}

## Limits read result.
export type LimitRead = {mem: Memory, next: Int}

## Memory argument read result.
export type MemArgRead = {arg: MemArg, next: Int}

## Instruction read result.
export type InstrRead = {instr: Instr, next: Int}

## Block type read result.
export type BlockTypeRead = {bt: BlockType, next: Int}

## Function body read result.
export type BodyRead = {body: FuncBody, next: Int}

pure byte_at(data: Bytes, pos: Int) -> Result[Int, DecodeError] {
  if data.byte_at(pos) == null {
    Err(Truncated(pos))
  } else {
    Ok(data.byte_at(pos) ?? -1)
  }
}

# Counts, sizes and indices are u32.
pure read_u(data: Bytes, pos: Int) -> Result[LebVal, DecodeError] {
  match leb.decode_u32(data, pos) {
    Ok(r) => Ok({value: r.value, next: r.next})
    Err(.Truncated) => Err(Truncated(pos))
    Err(.Overflow(s)) => Err(Overflow(s))
    else => Err(Truncated(pos))
  }
}

# WABT reads memory offsets and limits as 64-bit fields; the validator bounds them.
pure read_u64(data: Bytes, pos: Int) -> Result[LebVal, DecodeError] {
  match leb.decode_u(data, pos) {
    Ok(r) => Ok({value: r.value, next: r.next})
    Err(.Truncated) => Err(Truncated(pos))
    Err(.Overflow(s)) => Err(Overflow(s))
    else => Err(Truncated(pos))
  }
}

# The i32.const immediate.
pure read_s32(data: Bytes, pos: Int) -> Result[LebVal, DecodeError] {
  match leb.decode_s32(data, pos) {
    Ok(r) => Ok({value: r.value, next: r.next})
    Err(.Truncated) => Err(Truncated(pos))
    Err(.Overflow(s)) => Err(Overflow(s))
    else => Err(Truncated(pos))
  }
}

# The i64.const immediate.
pure read_s(data: Bytes, pos: Int) -> Result[LebVal, DecodeError] {
  match leb.decode_s(data, pos) {
    Ok(r) => Ok({value: r.value, next: r.next})
    Err(.Truncated) => Err(Truncated(pos))
    Err(.Overflow(s)) => Err(Overflow(s))
    else => Err(Truncated(pos))
  }
}

pure read_name(data: Bytes, pos: Int) -> Result[NameRead, DecodeError] {
  let len = read_u(data, pos)?
  return Err(Truncated(len.next)) when len.value > data.len() - len.next

  let slice = data.slice(len.next, len.value)
  if let Ok(name) = slice.utf8() {
    Ok({name: name, next: len.next + len.value})
  } else {
    Err(BadName(len.next))
  }
}

pure val_type(data: Bytes, pos: Int) -> Result[ValRead, DecodeError] {
  let b = byte_at(data, pos)?
  if b == 127 {
    Ok({vt: I32, next: pos + 1})
  } else if b == 126 {
    Ok({vt: I64, next: pos + 1})
  } else if b == 125 {
    Ok({vt: F32, next: pos + 1})
  } else if b == 124 {
    Ok({vt: F64, next: pos + 1})
  } else {
    Err(BadValType(b))
  }
}

pure decode_type_vec(data: Bytes, pos: Int) -> Result[TypeVec, DecodeError] {
  let count = read_u(data, pos)?
  var vals: List[ValType] = []
  var i: Int = count.next
  var k: Int = 0
  while k < count.value {
    let v = val_type(data, i)?
    vals = vals + [v.vt]
    i = v.next
    k = k + 1
  }

  Ok({vals: vals, next: i})
}

pure decode_types(data: Bytes, start: Int, end: Int) -> Result[List[FuncType], DecodeError] {
  let count = read_u(data, start)?
  var types: List[FuncType] = []
  var i: Int = count.next
  var k: Int = 0
  while k < count.value {
    return Err(Truncated(i)) when i >= end
    let form = byte_at(data, i)?
    return Err(BadTypeForm(form)) when form != 96

    let params = decode_type_vec(data, i + 1)?
    let results = decode_type_vec(data, params.next)?
    types = types + [{params: params.vals, results: results.vals}]
    i = results.next
    k = k + 1
  }

  return Err(SectionMismatch) when i != end
  Ok(types)
}

pure decode_func_types(data: Bytes, start: Int, end: Int) -> Result[List[Int], DecodeError] {
  let count = read_u(data, start)?
  var i: Int = count.next
  var k: Int = 0
  let idxs = collect {
    while k < count.value {
      let v = read_u(data, i)?
      yield v.value
      i = v.next
      k = k + 1
    }
  }

  return Err(SectionMismatch) when i != end
  Ok(idxs)
}

pure decode_limits(data: Bytes, pos: Int) -> Result[LimitRead, DecodeError] {
  let flags = byte_at(data, pos)?
  return Err(BadLimits(flags)) when flags != 0 and flags != 1

  let min = read_u64(data, pos + 1)?
  if flags == 1 {
    let max = read_u64(data, min.next)?
    Ok({mem: {flags: flags, min: min.value, max: max.value}, next: max.next})
  } else {
    Ok({mem: {flags: flags, min: min.value, max: -1}, next: min.next})
  }
}

pure decode_memories(data: Bytes, start: Int, end: Int) -> Result[List[Memory], DecodeError] {
  let count = read_u(data, start)?
  var mems: List[Memory] = []
  var i: Int = count.next
  var k: Int = 0
  while k < count.value {
    let m = decode_limits(data, i)?
    mems = mems + [m.mem]
    i = m.next
    k = k + 1
  }

  return Err(SectionMismatch) when i != end
  Ok(mems)
}

pure decode_exports(data: Bytes, start: Int, end: Int) -> Result[List[Export], DecodeError] {
  let count = read_u(data, start)?
  var exports: List[Export] = []
  var i: Int = count.next
  var k: Int = 0
  while k < count.value {
    let n = read_name(data, i)?
    let kind = byte_at(data, n.next)?
    let idx = read_u(data, n.next + 1)?
    let kind_enum = if kind == 0 {
      Func
    } else if kind == 1 {
      Table
    } else if kind == 2 {
      Mem
    } else if kind == 3 {
      Global
    } else {
      return Err(BadExportKind(kind))
    }
    exports = exports + [{name: n.name, kind: kind_enum, index: idx.value}]
    i = idx.next
    k = k + 1
  }

  return Err(SectionMismatch) when i != end
  Ok(exports)
}

pure decode_memarg(data: Bytes, pos: Int) -> Result[MemArgRead, DecodeError] {
  let align = read_u(data, pos)?
  let offset = read_u64(data, align.next)?
  Ok({arg: {align: align.value, offset: offset.value}, next: offset.next})
}

pure block_type(data: Bytes, pos: Int) -> Result[BlockTypeRead, DecodeError] {
  let b = byte_at(data, pos)?
  if b == 64 {
    Ok({bt: Empty, next: pos + 1})
  } else if b == 127 or b == 126 or b == 125 or b == 124 {
    let v = val_type(data, pos)?
    Ok({bt: Val(v.vt), next: v.next})
  } else {
    Err(BadBlockType(b))
  }
}

pure read_f32(data: Bytes, pos: Int) -> Result[LebVal, DecodeError] {
  if let Ok(v) = bytes.unpack_le(data, 4, offset: pos) {
    Ok({value: v, next: pos + 4})
  } else {
    Err(Truncated(pos))
  }
}

pure read_f64(data: Bytes, pos: Int) -> Result[LebVal, DecodeError] {
  if let Ok(v) = bytes.unpack_signed(data, pos, 8, "little") {
    Ok({value: v, next: pos + 8})
  } else {
    Err(Truncated(pos))
  }
}

pure make_mem_instr(kind: Instr, arg: MemArg) -> Instr {
  match kind {
    I32Load(_) => I32Load(arg)
    I64Load(_) => I64Load(arg)
    F32Load(_) => F32Load(arg)
    F64Load(_) => F64Load(arg)
    I32Load8U(_) => I32Load8U(arg)
    I32Load8S(_) => I32Load8S(arg)
    I32Load16U(_) => I32Load16U(arg)
    I32Load16S(_) => I32Load16S(arg)
    I64Load8U(_) => I64Load8U(arg)
    I64Load8S(_) => I64Load8S(arg)
    I64Load16U(_) => I64Load16U(arg)
    I64Load16S(_) => I64Load16S(arg)
    I64Load32U(_) => I64Load32U(arg)
    I64Load32S(_) => I64Load32S(arg)
    I32Store(_) => I32Store(arg)
    I32Store8(_) => I32Store8(arg)
    I32Store16(_) => I32Store16(arg)
    I64Store(_) => I64Store(arg)
    I64Store8(_) => I64Store8(arg)
    I64Store16(_) => I64Store16(arg)
    I64Store32(_) => I64Store32(arg)
    F32Store(_) => F32Store(arg)
    F64Store(_) => F64Store(arg)
    else => I32Load(arg)
  }
}

pure mem_instr(data: Bytes, pos: Int, kind: Instr) -> Result[InstrRead, DecodeError] {
  let m = decode_memarg(data, pos + 1)?
  Ok({instr: make_mem_instr(kind, m.arg), next: m.next})
}

# memory.size and memory.grow name a memory; only memory 0 exists here.
pure memory_index(data: Bytes, pos: Int) -> Result[Int, DecodeError] {
  let index = read_u(data, pos)?
  return Err(BadMemoryIndex(index.value)) when index.value != 0

  Ok(index.next)
}

pure decode_instr(data: Bytes, pos: Int) -> Result[InstrRead, DecodeError] {
  let op = byte_at(data, pos)?
  if op == 0 {
    Ok({instr: Unreachable, next: pos + 1})
  } else if op == 1 {
    Ok({instr: Nop, next: pos + 1})
  } else if op == 2 {
    let v = block_type(data, pos + 1)?
    Ok({instr: Block(v.bt), next: v.next})
  } else if op == 3 {
    let v = block_type(data, pos + 1)?
    Ok({instr: Loop(v.bt), next: v.next})
  } else if op == 4 {
    let v = block_type(data, pos + 1)?
    Ok({instr: If(v.bt), next: v.next})
  } else if op == 5 {
    Ok({instr: Else, next: pos + 1})
  } else if op == 11 {
    Ok({instr: End, next: pos + 1})
  } else if op == 12 {
    let v = read_u(data, pos + 1)?
    Ok({instr: Br(v.value), next: v.next})
  } else if op == 13 {
    let v = read_u(data, pos + 1)?
    Ok({instr: BrIf(v.value), next: v.next})
  } else if op == 15 {
    Ok({instr: Return, next: pos + 1})
  } else if op == 16 {
    let v = read_u(data, pos + 1)?
    Ok({instr: Call(v.value), next: v.next})
  } else if op == 26 {
    Ok({instr: Drop, next: pos + 1})
  } else if op == 27 {
    Ok({instr: Select, next: pos + 1})
  } else if op == 32 {
    let v = read_u(data, pos + 1)?
    Ok({instr: LocalGet(v.value), next: v.next})
  } else if op == 33 {
    let v = read_u(data, pos + 1)?
    Ok({instr: LocalSet(v.value), next: v.next})
  } else if op == 34 {
    let v = read_u(data, pos + 1)?
    Ok({instr: LocalTee(v.value), next: v.next})
  } else if op == 35 {
    let v = read_u(data, pos + 1)?
    Ok({instr: GlobalGet(v.value), next: v.next})
  } else if op == 36 {
    let v = read_u(data, pos + 1)?
    Ok({instr: GlobalSet(v.value), next: v.next})
  } else if op == 65 {
    let v = read_s32(data, pos + 1)?
    Ok({instr: I32Const(v.value), next: v.next})
  } else if op == 66 {
    let v = read_s(data, pos + 1)?
    Ok({instr: I64Const(v.value), next: v.next})
  } else if op == 67 {
    let v = read_f32(data, pos + 1)?
    Ok({instr: F32Const(v.value), next: v.next})
  } else if op == 68 {
    let v = read_f64(data, pos + 1)?
    Ok({instr: F64Const(v.value), next: v.next})
  } else if op == 40 {
    mem_instr(data, pos, I32Load({align: 0, offset: 0}))
  } else if op == 41 {
    mem_instr(data, pos, I64Load({align: 0, offset: 0}))
  } else if op == 42 {
    mem_instr(data, pos, F32Load({align: 0, offset: 0}))
  } else if op == 43 {
    mem_instr(data, pos, F64Load({align: 0, offset: 0}))
  } else if op == 44 {
    mem_instr(data, pos, I32Load8S({align: 0, offset: 0}))
  } else if op == 45 {
    mem_instr(data, pos, I32Load8U({align: 0, offset: 0}))
  } else if op == 46 {
    mem_instr(data, pos, I32Load16S({align: 0, offset: 0}))
  } else if op == 47 {
    mem_instr(data, pos, I32Load16U({align: 0, offset: 0}))
  } else if op == 48 {
    mem_instr(data, pos, I64Load8S({align: 0, offset: 0}))
  } else if op == 49 {
    mem_instr(data, pos, I64Load8U({align: 0, offset: 0}))
  } else if op == 50 {
    mem_instr(data, pos, I64Load16S({align: 0, offset: 0}))
  } else if op == 51 {
    mem_instr(data, pos, I64Load16U({align: 0, offset: 0}))
  } else if op == 52 {
    mem_instr(data, pos, I64Load32S({align: 0, offset: 0}))
  } else if op == 53 {
    mem_instr(data, pos, I64Load32U({align: 0, offset: 0}))
  } else if op == 54 {
    mem_instr(data, pos, I32Store({align: 0, offset: 0}))
  } else if op == 55 {
    mem_instr(data, pos, I64Store({align: 0, offset: 0}))
  } else if op == 56 {
    mem_instr(data, pos, F32Store({align: 0, offset: 0}))
  } else if op == 57 {
    mem_instr(data, pos, F64Store({align: 0, offset: 0}))
  } else if op == 58 {
    mem_instr(data, pos, I32Store8({align: 0, offset: 0}))
  } else if op == 59 {
    mem_instr(data, pos, I32Store16({align: 0, offset: 0}))
  } else if op == 60 {
    mem_instr(data, pos, I64Store8({align: 0, offset: 0}))
  } else if op == 61 {
    mem_instr(data, pos, I64Store16({align: 0, offset: 0}))
  } else if op == 62 {
    mem_instr(data, pos, I64Store32({align: 0, offset: 0}))
  } else if op == 69 {
    Ok({instr: I32Eqz, next: pos + 1})
  } else if op == 70 {
    Ok({instr: I32Eq, next: pos + 1})
  } else if op == 71 {
    Ok({instr: I32Ne, next: pos + 1})
  } else if op == 72 {
    Ok({instr: I32LtS, next: pos + 1})
  } else if op == 73 {
    Ok({instr: I32LtU, next: pos + 1})
  } else if op == 74 {
    Ok({instr: I32GtS, next: pos + 1})
  } else if op == 75 {
    Ok({instr: I32GtU, next: pos + 1})
  } else if op == 76 {
    Ok({instr: I32LeS, next: pos + 1})
  } else if op == 77 {
    Ok({instr: I32LeU, next: pos + 1})
  } else if op == 78 {
    Ok({instr: I32GeS, next: pos + 1})
  } else if op == 79 {
    Ok({instr: I32GeU, next: pos + 1})
  } else if op == 106 {
    Ok({instr: I32Add, next: pos + 1})
  } else if op == 107 {
    Ok({instr: I32Sub, next: pos + 1})
  } else if op == 108 {
    Ok({instr: I32Mul, next: pos + 1})
  } else if op == 109 {
    Ok({instr: I32DivS, next: pos + 1})
  } else if op == 110 {
    Ok({instr: I32DivU, next: pos + 1})
  } else if op == 111 {
    Ok({instr: I32RemS, next: pos + 1})
  } else if op == 112 {
    Ok({instr: I32RemU, next: pos + 1})
  } else if op == 113 {
    Ok({instr: I32And, next: pos + 1})
  } else if op == 114 {
    Ok({instr: I32Or, next: pos + 1})
  } else if op == 115 {
    Ok({instr: I32Xor, next: pos + 1})
  } else if op == 116 {
    Ok({instr: I32Shl, next: pos + 1})
  } else if op == 117 {
    Ok({instr: I32ShrS, next: pos + 1})
  } else if op == 118 {
    Ok({instr: I32ShrU, next: pos + 1})
  } else if op == 80 {
    Ok({instr: I64Eqz, next: pos + 1})
  } else if op == 81 {
    Ok({instr: I64Eq, next: pos + 1})
  } else if op == 82 {
    Ok({instr: I64Ne, next: pos + 1})
  } else if op == 83 {
    Ok({instr: I64LtS, next: pos + 1})
  } else if op == 84 {
    Ok({instr: I64LtU, next: pos + 1})
  } else if op == 85 {
    Ok({instr: I64GtS, next: pos + 1})
  } else if op == 86 {
    Ok({instr: I64GtU, next: pos + 1})
  } else if op == 87 {
    Ok({instr: I64LeS, next: pos + 1})
  } else if op == 88 {
    Ok({instr: I64LeU, next: pos + 1})
  } else if op == 89 {
    Ok({instr: I64GeS, next: pos + 1})
  } else if op == 90 {
    Ok({instr: I64GeU, next: pos + 1})
  } else if op == 124 {
    Ok({instr: I64Add, next: pos + 1})
  } else if op == 125 {
    Ok({instr: I64Sub, next: pos + 1})
  } else if op == 126 {
    Ok({instr: I64Mul, next: pos + 1})
  } else if op == 127 {
    Ok({instr: I64DivS, next: pos + 1})
  } else if op == 128 {
    Ok({instr: I64DivU, next: pos + 1})
  } else if op == 129 {
    Ok({instr: I64RemS, next: pos + 1})
  } else if op == 130 {
    Ok({instr: I64RemU, next: pos + 1})
  } else if op == 131 {
    Ok({instr: I64And, next: pos + 1})
  } else if op == 132 {
    Ok({instr: I64Or, next: pos + 1})
  } else if op == 133 {
    Ok({instr: I64Xor, next: pos + 1})
  } else if op == 134 {
    Ok({instr: I64Shl, next: pos + 1})
  } else if op == 135 {
    Ok({instr: I64ShrS, next: pos + 1})
  } else if op == 136 {
    Ok({instr: I64ShrU, next: pos + 1})
  } else if op == 146 {
    Ok({instr: F32Add, next: pos + 1})
  } else if op == 147 {
    Ok({instr: F32Sub, next: pos + 1})
  } else if op == 148 {
    Ok({instr: F32Mul, next: pos + 1})
  } else if op == 149 {
    Ok({instr: F32Div, next: pos + 1})
  } else if op == 150 {
    Ok({instr: F32Min, next: pos + 1})
  } else if op == 151 {
    Ok({instr: F32Max, next: pos + 1})
  } else if op == 139 {
    Ok({instr: F32Abs, next: pos + 1})
  } else if op == 140 {
    Ok({instr: F32Neg, next: pos + 1})
  } else if op == 160 {
    Ok({instr: F64Add, next: pos + 1})
  } else if op == 161 {
    Ok({instr: F64Sub, next: pos + 1})
  } else if op == 162 {
    Ok({instr: F64Mul, next: pos + 1})
  } else if op == 163 {
    Ok({instr: F64Div, next: pos + 1})
  } else if op == 164 {
    Ok({instr: F64Min, next: pos + 1})
  } else if op == 165 {
    Ok({instr: F64Max, next: pos + 1})
  } else if op == 153 {
    Ok({instr: F64Abs, next: pos + 1})
  } else if op == 154 {
    Ok({instr: F64Neg, next: pos + 1})
  } else if op == 167 {
    Ok({instr: I32WrapI64, next: pos + 1})
  } else if op == 168 {
    Ok({instr: I32TruncF32S, next: pos + 1})
  } else if op == 169 {
    Ok({instr: I32TruncF32U, next: pos + 1})
  } else if op == 170 {
    Ok({instr: I32TruncF64S, next: pos + 1})
  } else if op == 171 {
    Ok({instr: I32TruncF64U, next: pos + 1})
  } else if op == 172 {
    Ok({instr: I64ExtendI32S, next: pos + 1})
  } else if op == 173 {
    Ok({instr: I64ExtendI32U, next: pos + 1})
  } else if op == 174 {
    Ok({instr: I64TruncF32S, next: pos + 1})
  } else if op == 175 {
    Ok({instr: I64TruncF32U, next: pos + 1})
  } else if op == 176 {
    Ok({instr: I64TruncF64S, next: pos + 1})
  } else if op == 177 {
    Ok({instr: I64TruncF64U, next: pos + 1})
  } else if op == 178 {
    Ok({instr: F32ConvertI32S, next: pos + 1})
  } else if op == 179 {
    Ok({instr: F32ConvertI32U, next: pos + 1})
  } else if op == 180 {
    Ok({instr: F32ConvertI64S, next: pos + 1})
  } else if op == 181 {
    Ok({instr: F32ConvertI64U, next: pos + 1})
  } else if op == 183 {
    Ok({instr: F64ConvertI32S, next: pos + 1})
  } else if op == 184 {
    Ok({instr: F64ConvertI32U, next: pos + 1})
  } else if op == 185 {
    Ok({instr: F64ConvertI64S, next: pos + 1})
  } else if op == 186 {
    Ok({instr: F64ConvertI64U, next: pos + 1})
  } else if op == 182 {
    Ok({instr: F32DemoteF64, next: pos + 1})
  } else if op == 187 {
    Ok({instr: F64PromoteF32, next: pos + 1})
  } else if op == 188 {
    Ok({instr: I32ReinterpretF32, next: pos + 1})
  } else if op == 190 {
    Ok({instr: F32ReinterpretI32, next: pos + 1})
  } else if op == 189 {
    Ok({instr: I64ReinterpretF64, next: pos + 1})
  } else if op == 191 {
    Ok({instr: F64ReinterpretI64, next: pos + 1})
  } else if op == 192 {
    Ok({instr: I32Extend8S, next: pos + 1})
  } else if op == 193 {
    Ok({instr: I32Extend16S, next: pos + 1})
  } else if op == 194 {
    Ok({instr: I64Extend8S, next: pos + 1})
  } else if op == 195 {
    Ok({instr: I64Extend16S, next: pos + 1})
  } else if op == 196 {
    Ok({instr: I64Extend32S, next: pos + 1})
  } else if op == 63 {
    Ok({instr: MemorySize, next: memory_index(data, pos + 1)?})
  } else if op == 64 {
    Ok({instr: MemoryGrow, next: memory_index(data, pos + 1)?})
  } else {
    Err(BadOpcode(op))
  }
}

pure decode_body(data: Bytes, start: Int, section_end: Int) -> Result[BodyRead, DecodeError] {
  let size = read_u(data, start)?
  return Err(Truncated(start)) when size.value > section_end - size.next

  let body_end = size.next + size.value
  let groups = read_u(data, size.next)?
  var i: Int = groups.next
  var g = 0
  var total = 0
  let locals: List[ValType] = collect {
    while g < groups.value {
      let cnt = read_u(data, i)?
      total = total + cnt.value
      return Err(TooManyLocals(total)) when total > MAX_FUNCTION_LOCALS
      let v = val_type(data, cnt.next)?
      for _ in range(cnt.value) { yield v.vt }

      i = v.next
      g = g + 1
    }
  }

  var instrs: List[Instr] = []
  while i < body_end {
    let d = decode_instr(data, i)?
    return Err(Truncated(i)) when d.next > body_end
    instrs = instrs + [d.instr]
    i = d.next
  }

  Ok({body: {locals: locals, instrs: instrs}, next: body_end})
}

## Decodes a complete module from `data`.
export pure decode(data: Bytes) -> Result[WasmModule, DecodeError] {
  guard data.len() >= 8 else { return Err(Truncated(0)) }
  if byte_at(data, 0)? != 0 or byte_at(data, 1)? != 97 or byte_at(data, 2)? != 115 or byte_at(data, 3)? != 109 {
    return Err(BadMagic)
  }

  let v0 = byte_at(data, 4)?
  let v1 = byte_at(data, 5)?
  let v2 = byte_at(data, 6)?
  let v3 = byte_at(data, 7)?
  return Err(BadVersion(v0, v1, v2, v3)) when v0 != 1 or v1 != 0 or v2 != 0 or v3 != 0

  var types: List[FuncType] = []
  var func_types = []
  var memories: List[Memory] = []
  var exports: List[Export] = []
  var bodies: List[FuncBody] = []
  var pos: Int = 8
  var last_id: Int = 0
  var seen_type: Bool = false
  var seen_func: Bool = false
  var seen_mem: Bool = false
  var seen_export: Bool = false
  var seen_code: Bool = false
  while pos < data.len() {
    let sid = byte_at(data, pos)?
    pos = pos + 1
    let sz = read_u(data, pos)?
    return Err(Truncated(sz.next)) when sz.value > data.len() - sz.next

    let start = sz.next
    let end = start + sz.value
    if sid != 1 and sid != 3 and sid != 5 and sid != 7 and sid != 10 {
      return Err(UnknownSection(sid))
    }

    return Err(OutOfOrder(sid)) when sid < last_id

    if sid == 1 {
      return Err(DuplicateSection(1)) when seen_type
      seen_type = true
      types = decode_types(data, start, end)?
    }

    if sid == 3 {
      return Err(DuplicateSection(3)) when seen_func
      seen_func = true
      func_types = decode_func_types(data, start, end)?
    }

    if sid == 5 {
      return Err(DuplicateSection(5)) when seen_mem
      seen_mem = true
      memories = decode_memories(data, start, end)?
    }

    if sid == 7 {
      return Err(DuplicateSection(7)) when seen_export
      seen_export = true
      exports = decode_exports(data, start, end)?
    }

    if sid == 10 {
      return Err(DuplicateSection(10)) when seen_code
      seen_code = true
      let count = read_u(data, start)?
      var i: Int = count.next
      var k: Int = 0
      var new_bodies: List[FuncBody] = []
      var locals: Int = 0
      while k < count.value {
        let b = decode_body(data, i, end)?
        locals = locals + b.body.locals.len()
        return Err(TooManyLocals(locals)) when locals > MAX_MODULE_LOCALS
        new_bodies = new_bodies + [b.body]
        i = b.next
        k = k + 1
      }

      return Err(SectionMismatch) when i != end
      bodies = new_bodies
    }

    last_id = sid
    pos = end
  }

  Ok({types: types, func_types: func_types, memories: memories, exports: exports, bodies: bodies})
}
