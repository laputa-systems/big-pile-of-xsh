##! WebAssembly binary decoder for xwasm (scoped core).
##! Decodes the magic/version header and every section of the 1.0 format
##! except imports, plus the data count section. Custom sections are checked
##! for a valid name and dropped. Unsupported features are rejected
##! explicitly; `unsupported` tells them apart from malformed input. All
##! reads are bounds-checked through leb and byte accessors.

use leb

## Decode failure kinds. `Truncated` and `Overflow` come from LEB128;
## structural failures are named separately.
export enum DecodeError {
    BadMagic,
    BadVersion(Int, Int, Int, Int),
    Truncated(Int),
    Overflow(Int),
    UnknownSection(Int),
    UnsupportedSection(Int),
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
    BadTableType(Int),
    BadTableLimits(Int),
    BadElementKind(Int),
    BadDataSegment(Int),
    MemoryIndexed(Int),
    BadMutability(Int),
    BadSegment(Int),
    BadDataCount(Int, Int),
    BadPrefixedOpcode(Int),
    BadElementExpression(Int),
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

## Block type: empty, a single value type, or the index of a function type that also
## gives the values a block takes from the stack.
export enum BlockType { Empty, Val(ValType), Type(Int) }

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
    BrTable(List[Int], Int),
    CallIndirect(Int, Int),
    I32Clz,
    I32Ctz,
    I32Popcnt,
    I32Rotl,
    I32Rotr,
    I64Clz,
    I64Ctz,
    I64Popcnt,
    I64Rotl,
    I64Rotr,
    F32Eq,
    F32Ne,
    F32Lt,
    F32Gt,
    F32Le,
    F32Ge,
    F64Eq,
    F64Ne,
    F64Lt,
    F64Gt,
    F64Le,
    F64Ge,
    F32Ceil,
    F32Floor,
    F32Trunc,
    F32Nearest,
    F32Sqrt,
    F32Copysign,
    F64Ceil,
    F64Floor,
    F64Trunc,
    F64Nearest,
    F64Sqrt,
    F64Copysign,
    I32TruncSatF32S,
    I32TruncSatF32U,
    I32TruncSatF64S,
    I32TruncSatF64U,
    I64TruncSatF32S,
    I64TruncSatF32U,
    I64TruncSatF64S,
    I64TruncSatF64U,
    MemoryInit(Int),
    DataDrop(Int),
    MemoryCopy,
    MemoryFill,
    TableInit(Int, Int),
    ElemDrop(Int),
    TableCopy(Int, Int),
}

## One decoded function body: expanded locals and instructions.
export type FuncBody = {locals: List[ValType], instrs: List[Instr]}

## A funcref table: flags byte plus minimum (and maximum when flags & 1).
export type TableDef = {flags: Int, min: Int, max: Int}

## A global: value type, mutability and initializer without its `End`.
export type GlobalDef = {vt: ValType, mutable: Bool, init: List[Instr]}

## When a segment is copied: on start, by an instruction, or never (a declarative
## element segment).
export enum SegmentMode { Active, Passive, Declarative }

## An element segment: table, offset expression and function indices, -1 for a null
## reference. Only an active segment has a table and an offset. `expressions` says
## that the binary form writes each item as an expression.
export type Element = {
  table: Int,
  offset: List[Instr],
  funcs: List[Int],
  mode: SegmentMode,
  expressions: Bool = false,
}

## A data segment: memory, offset expression and bytes. Only an active segment has
## a memory and an offset.
export type Data = {memory: Int, offset: List[Instr], bytes: Bytes, mode: SegmentMode}

## A custom section: its content without the name, and the id of the last section before it
## that is no custom one, or 0.
export type Custom = {name: Str, content: Bytes, after: Int}

## A fully decoded module.
export type WasmModule = {
  types: List[FuncType],
  func_types: List[Int],
  memories: List[Memory],
  exports: List[Export],
  bodies: List[FuncBody],
  tables: List[TableDef] = [],
  globals: List[GlobalDef] = [],
  elements: List[Element] = [],
  data: List[Data] = [],
  start: Int? = null,
  has_data_count: Bool = false,
  customs: List[Custom] = [],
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

## List of indices read result.
export type IndexVec = {indices: List[Int], next: Int}

## Constant expression read result; `End` is consumed and not kept.
export type ExprRead = {instrs: List[Instr], next: Int}

## Export entry read result.
export type ExportRead = {entry: Export, next: Int}

## Global read result.
export type GlobalRead = {global: GlobalDef, next: Int}

## Element segment read result.
export type ElementRead = {element: Element, next: Int}

## Data segment read result.
export type DataRead = {data: Data, next: Int}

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

# A block type: at most five bytes, from -2^32 to 2^32 - 1.
pure read_s33(data: Bytes, pos: Int) -> Result[LebVal, DecodeError] {
  let read = read_s(data, pos)?
  let fits = read.next - pos <= 5 and read.value >= -4294967296 and read.value <= 4294967295
  if fits { Ok(read) } else { Err(Overflow(33)) }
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
  var i = count.next
  let vals: List[ValType] = collect {
    for _ in range(count.value) {
      let v = val_type(data, i)?
      yield v.vt
      i = v.next
    }
  }

  Ok({vals: vals, next: i})
}

pure decode_types(data: Bytes, start: Int, end: Int) -> Result[List[FuncType], DecodeError] {
  let count = read_u(data, start)?
  var i = count.next
  let types: List[FuncType] = collect {
    for _ in range(count.value) {
      return Err(Truncated(i)) when i >= end
      let form = byte_at(data, i)?
      return Err(BadTypeForm(form)) when form != 96

      let params = decode_type_vec(data, i + 1)?
      let results = decode_type_vec(data, params.next)?
      yield FuncType(params: params.vals, results: results.vals)
      i = results.next
    }
  }

  return Err(SectionMismatch) when i != end
  Ok(types)
}

# `count` u32 values, one after another.
pure read_indices(data: Bytes, start: Int, count: Int) -> Result[IndexVec, DecodeError] {
  var i = start
  let indices = collect {
    for _ in range(count) {
      let v = read_u(data, i)?
      yield v.value
      i = v.next
    }
  }

  Ok({indices: indices, next: i})
}

pure decode_func_types(data: Bytes, start: Int, end: Int) -> Result[List[Int], DecodeError] {
  let count = read_u(data, start)?
  let read = read_indices(data, count.next, count.value)?
  return Err(SectionMismatch) when read.next != end
  Ok(read.indices)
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
  var i = count.next
  let mems: List[Memory] = collect {
    for _ in range(count.value) {
      let m = decode_limits(data, i)?
      yield m.mem
      i = m.next
    }
  }

  return Err(SectionMismatch) when i != end
  Ok(mems)
}

pure decode_export(data: Bytes, pos: Int) -> Result[ExportRead, DecodeError] {
  let n = read_name(data, pos)?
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
  Ok({entry: {name: n.name, kind: kind_enum, index: idx.value}, next: idx.next})
}

pure decode_exports(data: Bytes, start: Int, end: Int) -> Result[List[Export], DecodeError] {
  let count = read_u(data, start)?
  var i = count.next
  let exports: List[Export] = collect {
    for _ in range(count.value) {
      let read = decode_export(data, i)?
      yield read.entry
      i = read.next
    }
  }

  return Err(SectionMismatch) when i != end
  Ok(exports)
}

# Tables hold function references (0x70); limits are written as for memories.
# The two bytes 0x40 0x00 start a table with an initializer.
pure decode_tables(data: Bytes, start: Int, end: Int) -> Result[List[TableDef], DecodeError] {
  let count = read_u(data, start)?
  var i = count.next
  let tables: List[TableDef] = collect {
    for _ in range(count.value) {
      let element = byte_at(data, i)?
      return Err(BadTableType(element)) when element == 64 and byte_at(data, i + 1)? == 0
      return Err(BadTableType(-1)) when element == 64
      return Err(BadTableType(element)) when element != 112

      let flags = byte_at(data, i + 1)?
      return Err(BadTableLimits(flags)) when flags > 1

      let read = decode_limits(data, i + 1)?
      yield TableDef(flags: read.mem.flags, min: read.mem.min, max: read.mem.max)
      i = read.next
    }
  }

  return Err(SectionMismatch) when i != end
  Ok(tables)
}

# An initializer or segment offset: instructions up to and including `end`.
# Only the validator decides whether they are constant.
pure decode_expr(data: Bytes, start: Int, end: Int) -> Result[ExprRead, DecodeError] {
  var i = start
  let instrs: List[Instr] = collect {
    loop {
      return Err(Truncated(i)) when i >= end
      let d = decode_instr(data, i)?
      i = d.next
      break when d.instr == End

      yield d.instr
    }
  }

  Ok({instrs: instrs, next: i})
}

pure decode_global(data: Bytes, pos: Int, end: Int) -> Result[GlobalRead, DecodeError] {
  let v = val_type(data, pos)?
  let mutability = byte_at(data, v.next)?
  return Err(BadMutability(mutability)) when mutability > 1

  let init = decode_expr(data, v.next + 1, end)?
  Ok({global: {vt: v.vt, mutable: mutability == 1, init: init.instrs}, next: init.next})
}

pure decode_globals(data: Bytes, start: Int, end: Int) -> Result[List[GlobalDef], DecodeError] {
  let count = read_u(data, start)?
  var i = count.next
  let globals: List[GlobalDef] = collect {
    for _ in range(count.value) {
      let read = decode_global(data, i, end)?
      yield read.global
      i = read.next
    }
  }

  return Err(SectionMismatch) when i != end
  Ok(globals)
}

# One function reference: `ref.func INDEX end`, or `ref.null func end` read as -1.
pure element_expr(data: Bytes, pos: Int) -> Result[LebVal, DecodeError] {
  let op = byte_at(data, pos)?
  var read = {value: -1, next: pos + 2}
  if op == 210 {
    read = read_u(data, pos + 1)?
  } else if op == 208 {
    let heap_type = byte_at(data, pos + 1)?
    return Err(BadElementExpression(op)) when heap_type != 112
  } else {
    return Err(BadElementExpression(op))
  }

  return Err(BadElementExpression(op)) when byte_at(data, read.next)? != 11

  Ok({value: read.value, next: read.next + 1})
}

# Bit 0 of the kind marks a segment that is not copied on start. Bit 1 then tells
# declarative from passive, and otherwise says that the segment names its table.
# Bit 2 says that the items are expressions. Kinds 0 and 4 name no item type.
pure decode_element(data: Bytes, pos: Int, end: Int) -> Result[ElementRead, DecodeError] {
  let kind = read_u(data, pos)?
  return Err(BadSegment(kind.value)) when kind.value > 7

  let expressions = kind.value >= 4
  let form = kind.value % 4
  let mode = if form == 1 { Passive } else if form == 3 { Declarative } else { Active }
  let table = if form == 2 { read_u(data, kind.next)? } else { {value: 0, next: kind.next} }
  var offset = ExprRead([], table.next)
  if mode == .Active { offset = decode_expr(data, table.next, end)? }

  var first = offset.next
  if form != 0 {
    let item = byte_at(data, first)?
    first += 1
    if expressions {
      return Err(BadValType(item)) when item == 111 or item == 99 or item == 100
      return Err(BadElementKind(item)) when item != 112
    } else {
      return Err(BadElementKind(item)) when item != 0
    }
  }

  let count = read_u(data, first)?
  var i = count.next
  let funcs = collect {
    for _ in range(count.value) {
      let read = if expressions { element_expr(data, i)? } else { read_u(data, i)? }
      yield read.value
      i = read.next
    }
  }

  let element = Element(table: table.value, offset: offset.instrs, funcs:, mode:, expressions:)
  Ok({element: element, next: i})
}

pure decode_elements(data: Bytes, start: Int, end: Int) -> Result[List[Element], DecodeError] {
  let count = read_u(data, start)?
  var i = count.next
  let elements: List[Element] = collect {
    for _ in range(count.value) {
      let read = decode_element(data, i, end)?
      yield read.element
      i = read.next
    }
  }

  return Err(SectionMismatch) when i != end
  Ok(elements)
}

# Kind 0 is an active segment of memory 0, kind 1 a passive one, and kind 2 is
# active and names its memory.
pure decode_data_segment(data: Bytes, pos: Int, end: Int) -> Result[DataRead, DecodeError] {
  let kind = read_u(data, pos)?
  return Err(BadDataSegment(kind.value)) when kind.value > 2

  let memory = if kind.value == 2 { read_u(data, kind.next)? } else { {value: 0, next: kind.next} }
  var offset = ExprRead([], memory.next)
  if kind.value != 1 { offset = decode_expr(data, memory.next, end)? }

  let size = read_u(data, offset.next)?
  return Err(Truncated(size.next)) when size.value > end - size.next

  let mode = if kind.value == 1 { Passive } else { Active }
  let segment = Data(memory.value, offset.instrs, data.slice(size.next, size.value), mode)
  Ok({data: segment, next: size.next + size.value})
}

pure decode_data(data: Bytes, start: Int, end: Int) -> Result[List[Data], DecodeError] {
  let count = read_u(data, start)?
  var i = count.next
  let segments: List[Data] = collect {
    for _ in range(count.value) {
      let read = decode_data_segment(data, i, end)?
      yield read.data
      i = read.next
    }
  }

  return Err(SectionMismatch) when i != end
  Ok(segments)
}

# Bit 6 of the alignment field says that a memory index follows.
pure decode_memarg(data: Bytes, pos: Int) -> Result[MemArgRead, DecodeError] {
  let align = read_u(data, pos)?
  return Err(BadMemoryIndex(read_u(data, align.next)?.value)) when align.value >= 64 and align.value < 128

  let offset = read_u64(data, align.next)?
  Ok({arg: {align: align.value, offset: offset.value}, next: offset.next})
}

# A block type is 0x40, a value type, or a type index written as a nonnegative
# s33. The validator checks the index.
pure block_type(data: Bytes, pos: Int) -> Result[BlockTypeRead, DecodeError] {
  let b = byte_at(data, pos)?
  if b == 64 {
    Ok({bt: Empty, next: pos + 1})
  } else if b == 127 or b == 126 or b == 125 or b == 124 {
    let v = val_type(data, pos)?
    Ok({bt: Val(v.vt), next: v.next})
  } else if b < 64 or b >= 128 {
    let index = read_s33(data, pos)?
    if index.value < 0 { Err(BadBlockType(b)) } else { Ok({bt: Type(index.value), next: index.next}) }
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

# Instructions name a memory; only memory 0 exists here.
pure memory_index(data: Bytes, pos: Int) -> Result[Int, DecodeError] {
  let index = read_u(data, pos)?
  return Err(BadMemoryIndex(index.value)) when index.value != 0

  Ok(index.next)
}

# Instructions that start with the byte 0xfc and a u32.
pure decode_prefixed(data: Bytes, pos: Int) -> Result[InstrRead, DecodeError] {
  let op = read_u(data, pos)?
  let next = op.next
  match op.value {
    0 => Ok({instr: I32TruncSatF32S, next: next})
    1 => Ok({instr: I32TruncSatF32U, next: next})
    2 => Ok({instr: I32TruncSatF64S, next: next})
    3 => Ok({instr: I32TruncSatF64U, next: next})
    4 => Ok({instr: I64TruncSatF32S, next: next})
    5 => Ok({instr: I64TruncSatF32U, next: next})
    6 => Ok({instr: I64TruncSatF64S, next: next})
    7 => Ok({instr: I64TruncSatF64U, next: next})
    8 => {
      let segment = read_u(data, next)?
      Ok({instr: MemoryInit(segment.value), next: memory_index(data, segment.next)?})
    }
    9 => {
      let segment = read_u(data, next)?
      Ok({instr: DataDrop(segment.value), next: segment.next})
    }
    10 => Ok({instr: MemoryCopy, next: memory_index(data, memory_index(data, next)?)?})
    11 => Ok({instr: MemoryFill, next: memory_index(data, next)?})
    12 => {
      let segment = read_u(data, next)?
      let table = read_u(data, segment.next)?
      Ok({instr: TableInit(segment.value, table.value), next: table.next})
    }
    13 => {
      let segment = read_u(data, next)?
      Ok({instr: ElemDrop(segment.value), next: segment.next})
    }
    14 => {
      let to = read_u(data, next)?
      let from = read_u(data, to.next)?
      Ok({instr: TableCopy(to.value, from.value), next: from.next})
    }
    else => Err(BadPrefixedOpcode(op.value))
  }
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
  } else if op == 14 {
    let count = read_u(data, pos + 1)?
    let targets = read_indices(data, count.next, count.value)?
    let default = read_u(data, targets.next)?
    Ok({instr: BrTable(targets.indices, default.value), next: default.next})
  } else if op == 15 {
    Ok({instr: Return, next: pos + 1})
  } else if op == 16 {
    let v = read_u(data, pos + 1)?
    Ok({instr: Call(v.value), next: v.next})
  } else if op == 17 {
    let type_index = read_u(data, pos + 1)?
    let table = read_u(data, type_index.next)?
    Ok({instr: CallIndirect(type_index.value, table.value), next: table.next})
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
  } else if op == 103 {
    Ok({instr: I32Clz, next: pos + 1})
  } else if op == 104 {
    Ok({instr: I32Ctz, next: pos + 1})
  } else if op == 105 {
    Ok({instr: I32Popcnt, next: pos + 1})
  } else if op == 119 {
    Ok({instr: I32Rotl, next: pos + 1})
  } else if op == 120 {
    Ok({instr: I32Rotr, next: pos + 1})
  } else if op == 121 {
    Ok({instr: I64Clz, next: pos + 1})
  } else if op == 122 {
    Ok({instr: I64Ctz, next: pos + 1})
  } else if op == 123 {
    Ok({instr: I64Popcnt, next: pos + 1})
  } else if op == 137 {
    Ok({instr: I64Rotl, next: pos + 1})
  } else if op == 138 {
    Ok({instr: I64Rotr, next: pos + 1})
  } else if op == 91 {
    Ok({instr: F32Eq, next: pos + 1})
  } else if op == 92 {
    Ok({instr: F32Ne, next: pos + 1})
  } else if op == 93 {
    Ok({instr: F32Lt, next: pos + 1})
  } else if op == 94 {
    Ok({instr: F32Gt, next: pos + 1})
  } else if op == 95 {
    Ok({instr: F32Le, next: pos + 1})
  } else if op == 96 {
    Ok({instr: F32Ge, next: pos + 1})
  } else if op == 97 {
    Ok({instr: F64Eq, next: pos + 1})
  } else if op == 98 {
    Ok({instr: F64Ne, next: pos + 1})
  } else if op == 99 {
    Ok({instr: F64Lt, next: pos + 1})
  } else if op == 100 {
    Ok({instr: F64Gt, next: pos + 1})
  } else if op == 101 {
    Ok({instr: F64Le, next: pos + 1})
  } else if op == 102 {
    Ok({instr: F64Ge, next: pos + 1})
  } else if op == 141 {
    Ok({instr: F32Ceil, next: pos + 1})
  } else if op == 142 {
    Ok({instr: F32Floor, next: pos + 1})
  } else if op == 143 {
    Ok({instr: F32Trunc, next: pos + 1})
  } else if op == 144 {
    Ok({instr: F32Nearest, next: pos + 1})
  } else if op == 145 {
    Ok({instr: F32Sqrt, next: pos + 1})
  } else if op == 152 {
    Ok({instr: F32Copysign, next: pos + 1})
  } else if op == 155 {
    Ok({instr: F64Ceil, next: pos + 1})
  } else if op == 156 {
    Ok({instr: F64Floor, next: pos + 1})
  } else if op == 157 {
    Ok({instr: F64Trunc, next: pos + 1})
  } else if op == 158 {
    Ok({instr: F64Nearest, next: pos + 1})
  } else if op == 159 {
    Ok({instr: F64Sqrt, next: pos + 1})
  } else if op == 166 {
    Ok({instr: F64Copysign, next: pos + 1})
  } else if op == 252 {
    decode_prefixed(data, pos + 1)
  } else {
    Err(BadOpcode(op))
  }
}

pure decode_body(data: Bytes, start: Int, section_end: Int) -> Result[BodyRead, DecodeError] {
  let size = read_u(data, start)?
  return Err(Truncated(start)) when size.value > section_end - size.next

  let body_end = size.next + size.value
  let groups = read_u(data, size.next)?
  var i = groups.next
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

  let instrs: List[Instr] = collect {
    while i < body_end {
      let d = decode_instr(data, i)?
      return Err(Truncated(i)) when d.next > body_end
      yield d.instr
      i = d.next
    }
  }

  Ok({body: {locals: locals, instrs: instrs}, next: body_end})
}

pure decode_bodies(data: Bytes, start: Int, end: Int) -> Result[List[FuncBody], DecodeError] {
  let count = read_u(data, start)?
  var i = count.next
  var locals = 0
  let bodies: List[FuncBody] = collect {
    for _ in range(count.value) {
      let b = decode_body(data, i, end)?
      locals = locals + b.body.locals.len()
      return Err(TooManyLocals(locals)) when locals > MAX_MODULE_LOCALS
      yield b.body
      i = b.next
    }
  }

  return Err(SectionMismatch) when i != end
  Ok(bodies)
}

# Position of a section in a module: the data count section (12) comes before code.
pure section_rank(id: Int) -> Int {
  if id == 12 { 10 } else if id >= 10 { id + 1 } else { id }
}

# An instruction decoder does not know the module. An index it refused belongs to
# an unsupported feature when the module defines what it names, and is an error otherwise.
pure in_module(e: DecodeError, memories: Int) -> DecodeError {
  if let BadMemoryIndex(index) = e { if index < memories { MemoryIndexed(index) } else { e } } else { e }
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
  var tables: List[TableDef] = []
  var memories: List[Memory] = []
  var globals: List[GlobalDef] = []
  var exports: List[Export] = []
  var start_func = null
  var elements: List[Element] = []
  var bodies: List[FuncBody] = []
  var segments: List[Data] = []
  var data_count = -1
  var customs: List[Custom] = []
  var pos: Int = 8
  var last_id: Int = 0
  while pos < data.len() {
    let sid = byte_at(data, pos)?
    pos = pos + 1
    let sz = read_u(data, pos)?
    return Err(Truncated(sz.next)) when sz.value > data.len() - sz.next

    let start = sz.next
    let end = start + sz.value
    pos = end
    if sid == 0 {
      # A custom section may stand anywhere and only its name is specified.
      let {name, next} = read_name(data, start)?
      return Err(Truncated(end)) when next > end

      customs += [Custom(name:, content: data[next..end], after: last_id)]
      continue
    }

    return Err(UnknownSection(sid)) when sid > 12
    return Err(OutOfOrder(sid)) when section_rank(sid) < section_rank(last_id)
    return Err(DuplicateSection(sid)) when sid == last_id

    last_id = sid
    if sid == 1 {
      types = decode_types(data, start, end)?
    } else if sid == 2 {
      let count = read_u(data, start)?
      return Err(UnsupportedSection(2)) when count.value > 0
      return Err(SectionMismatch) when count.next != end
    } else if sid == 3 {
      func_types = decode_func_types(data, start, end)?
    } else if sid == 4 {
      tables = decode_tables(data, start, end)?
    } else if sid == 5 {
      memories = decode_memories(data, start, end)?
    } else if sid == 6 {
      globals = decode_globals(data, start, end)?
    } else if sid == 7 {
      exports = decode_exports(data, start, end)?
    } else if sid == 8 {
      let index = read_u(data, start)?
      return Err(SectionMismatch) when index.next != end
      start_func = index.value
    } else if sid == 9 {
      elements = decode_elements(data, start, end)?
    } else if sid == 10 {
      match decode_bodies(data, start, end) {
        Ok(read) => bodies = read
        Err(e) => return Err(in_module(e, memories.len()))
      }
    } else if sid == 11 {
      segments = decode_data(data, start, end)?
    } else {
      let count = read_u(data, start)?
      return Err(SectionMismatch) when count.next != end
      data_count = count.value
    }
  }

  return Err(BadDataCount(data_count, segments.len())) when data_count >= 0 and data_count != segments.len()

  Ok(
    {
      types: types,
      func_types: func_types,
      memories: memories,
      exports: exports,
      bodies: bodies,
      tables: tables,
      globals: globals,
      elements: elements,
      data: segments,
      start: start_func,
      has_data_count: data_count >= 0,
      customs: customs,
    },
  )
}

# Names the feature an opcode without a decoder belongs to; null when the
# specification assigns the byte to none.
pure opcode_feature(op: Int) -> Str? {
  if op == 253 {
    "vector instructions"
  } else if op == 37 or op == 38 or op == 28 or (op >= 208 and op <= 210) {
    "reference instructions"
  } else if op == 20 or op == 21 or (op >= 212 and op <= 214) {
    "typed function references"
  } else if op == 18 or op == 19 {
    "tail calls"
  } else if (op >= 6 and op <= 10) or op == 24 or op == 25 or op == 31 {
    "exception handling"
  } else if op == 251 or op == 211 {
    "garbage collection"
  } else if op == 254 {
    "threads"
  } else {
    null
  }
}

# Names the feature a one-byte value type or reference type prefix belongs to.
pure type_feature(byte: Int) -> Str? {
  if byte == 123 {
    "vector types"
  } else if byte == 112 or byte == 111 {
    "reference types"
  } else if byte == 105 or byte == 116 {
    "exception handling"
  } else if byte == 99 or byte == 100 {
    "typed function references"
  } else if (byte >= 106 and byte <= 110) or (byte >= 113 and byte <= 115) {
    "garbage collection"
  } else {
    null
  }
}

# Flag 8, custom page sizes, is null: the official binary.wast calls it malformed.
pure limits_feature(flags: Int) -> Str? {
  if flags == 4 or flags == 5 {
    "64-bit memories and tables"
  } else if flags == 3 or flags == 7 {
    "threads"
  } else {
    null
  }
}

## The unsupported feature behind a decode error, or null when the input is malformed.
## Decoding stops at the first use of the feature, so the rest of the module is unchecked.
## `TooManyLocals` also gives null: it is a size limit, not a feature.
export pure unsupported(e: DecodeError) -> Str? {
  match e {
    UnsupportedSection(_) => "imports"
    UnknownSection(id) => if id == 13 { "exception handling" } else { null }
    BadTypeForm(form) => {
      if form == 78 or form == 79 or form == 80 or form == 94 or form == 95 { "garbage collection" } else { null }
    }
    BadOpcode(op) => opcode_feature(op)
    BadPrefixedOpcode(op) => {
      if op >= 15 and op <= 17 {
        "reference instructions"
      } else if op >= 19 and op <= 22 {
        "wide arithmetic"
      } else {
        null
      }
    }
    MemoryIndexed(_) => "multiple memories"
    BadValType(byte) => type_feature(byte)
    BadBlockType(byte) => type_feature(byte)
    BadTableType(byte) => {
      if byte == 64 { "table initializers" } else if byte == 123 { null } else { type_feature(byte) }
    }
    BadLimits(flags) => limits_feature(flags)
    BadTableLimits(flags) => if flags == 4 or flags == 5 { limits_feature(flags) } else { null }
    else => null
  }
}
