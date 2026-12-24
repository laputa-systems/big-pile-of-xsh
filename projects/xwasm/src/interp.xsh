##! Reference interpreter for the scoped xwasm core.
##! Deterministic, fuel-bounded, no host access. Values are stored as
##! bit patterns in XSH Int: i32 values are sign-extended into 64
##! bits, i64 values are the raw 64-bit pattern, and f32/f64 values
##! are their IEEE-754 bit patterns (f32 zero-extended from 32 bits).
##! XSH integer arithmetic is checked, so every arithmetic operation
##! wraps explicitly into the 32- or 64-bit range before it is applied.

use decode
use float
use validate

# Host allocation bound: 1024 pages are 64 MiB.
const MAX_PAGES = 1024

# Trap kinds raised by execution.
## Trap kinds raised by execution.
export enum Trap {
    Unreachable,
    IntegerDivideByZero,
    IntegerOverflow,
    InvalidConversionToInteger,
    OutOfBoundsMemoryAccess,
    StackOverflow,
    FuelExhausted,
    BadFuncIndex(Int),
    BadLocalIndex(Int),
    BadExport(Str),
    BadArguments,
    MemoryTooLarge,
    UndefinedElement,
    UninitializedElement,
    IndirectCallTypeMismatch,
    OutOfBoundsTableAccess,
}

# A runtime value: kind plus bit pattern.
## A runtime value: kind plus bit pattern.
export enum Value {
    I32(Int),
    I64(Int),
    F32(Int),
    F64(Int),
}

# Linear memory is sparse. A cell holds eight bytes as one little-endian
# word, a chunk holds 64 cells, and a chunk that was never written is
# absent and reads as zero. Only `execute` writes chunks, through one
# mutable local, so a store updates a single cell in place.
## Linear memory: its size in bytes and the 512-byte chunks written so far.
export type Memory = {size: Int, chunks: Map[Int, List[Int]]}

# Tables are sparse like memory: a slot that no element segment filled is absent.
## A funcref table: its size and the function index in each initialized slot.
export type Table = {size: Int, slots: Map[Int, Int]}

# An active or declarative segment is dropped once the module has started.
## What `table.init` and `memory.init` read: the function indices of each element
## segment, -1 for null, and the bytes of each data segment. A dropped segment is empty.
export type Segments = {elements: List[List[Int]], data: List[Bytes]}

const NO_SEGMENTS = Segments(elements: [], data: [])

# Writes made before a trap stay visible.
## A call result: values or a trap (null means success), the unspent fuel, and the
## memory, globals, tables and segments the call left behind.
export type CallResult = {
  values: List[Value],
  trap: Trap?,
  memory: Memory,
  fuel: Int,
  globals: List[Value] = [],
  tables: List[Table] = [],
  segments: Segments = NO_SEGMENTS,
}

## Why a module did not start: it is invalid, or a segment or its start function trapped.
export enum StartError { Invalid(validate.ValidateError), Trapped(Trap) }

## Instance state: the decoded module, one linear memory, the global values, the
## tables and the segments that were not dropped.
export type Instance = {
  module: decode.WasmModule,
  memory: Memory,
  globals: List[Value] = [],
  tables: List[Table] = [],
  segments: Segments = NO_SEGMENTS,
}

# A caller waiting for the current function to return.
type Caller = {
  func: Int,
  locals: List[Value],
  stack: List[Value],
  frames: List[Frame],
  ends: List[Int],
  elses: List[Int],
  pc: Int,
}

# Pop result: remaining stack and the popped bit pattern.
## Pop result: remaining stack and the popped bit pattern.
export type PopResult = {stack: List[Value], value: Int}

# Two-value pop: remaining stack, first operand (a) and second (b).
## Two-value pop: remaining stack, first operand (a) and second (b).
export type Pop2Result = {stack: List[Value], a: Int, b: Int}

# The operands of a bulk instruction, read as unsigned.
type Span = {stack: List[Value], to: Int, from: Int, count: Int}

# Control frame for structured instructions.
## Control frame for structured instructions.
export type Frame = {
  kind: Int,
  entry: Int,
  else_pc: Int,
  end_pc: Int,
  height: Int,
  params: List[decode.ValType],
  results: List[decode.ValType],
  skipped: Bool,
}

pure u32(v: Int) -> Int {
  v.word_and(4294967295)
}

pure sign_extend(v: Int, bits: Int) -> Int {
  let shift = 64 - bits
  v.word_shl(shift).word_sar(shift)
}

pure s32(v: Int) -> Int {
  sign_extend(v, 32)
}

# Signed low halves keep the partial products of a wrapping multiply representable.
type Halves = {hi: Int, lo: Int}

pure halves(value: Int) -> Halves {
  let lo = s32(value)
  let hi = value.word_sar(32) + (if lo < 0 { 1 } else { 0 })
  {hi: hi, lo: lo}
}

pure combine(hi: Int, lo: Int) -> Int {
  let high = hi + lo.word_sar(32)
  high.word_shl(32).word_or(u32(lo))
}

pure multiply64(a: Int, b: Int) -> Int {
  let x = halves(a)
  let y = halves(b)
  let cross = s32(x.hi * y.lo) + s32(x.lo * y.hi)
  combine(cross, x.lo * y.lo)
}

pure div_s32(a: Int, b: Int) -> Result[Int, Trap] {
  if b == 0 {
    Err(IntegerDivideByZero)
  } else if a == -2147483648 and b == -1 {
    Err(IntegerOverflow)
  } else {
    Ok(s32(a / b))
  }
}

pure div_u32(a: Int, b: Int) -> Result[Int, Trap] {
  if u32(b) == 0 { Err(IntegerDivideByZero) } else { Ok(s32(u32(a) / u32(b))) }
}

pure rem_s32(a: Int, b: Int) -> Result[Int, Trap] {
  if b == 0 { Err(IntegerDivideByZero) } else { Ok(s32(a % b)) }
}

pure rem_u32(a: Int, b: Int) -> Result[Int, Trap] {
  if u32(b) == 0 { Err(IntegerDivideByZero) } else { Ok(s32(u32(a) % u32(b))) }
}

pure div_s64(a: Int, b: Int) -> Result[Int, Trap] {
  if b == 0 {
    Err(IntegerDivideByZero)
  } else if a == -9223372036854775807 - 1 and b == -1 {
    Err(IntegerOverflow)
  } else {
    Ok(a / b)
  }
}

type Division = {quotient: Int, remainder: Int}

pure divide_unsigned(a: Int, b: Int) -> Result[Division, Trap] {
  return Err(IntegerDivideByZero) when b == 0

  return Ok({quotient: a, remainder: 0}) when b == 1

  if b < 0 {
    return Ok({quotient: 1, remainder: a - b}) when a < 0 and a >= b

    return Ok({quotient: 0, remainder: a})
  }

  return Ok({quotient: a / b, remainder: a % b}) when a >= 0

  # Divide the upper 63 bits first. Compare against b - r before doubling r
  # because the intermediate unsigned remainder can exceed the signed limit.
  let half = a.word_shr(1)
  let q = half / b * 2
  let r = half % b
  let tail = r + a.word_and(1)
  let gap = b - r
  if tail >= gap {
    Ok({quotient: q + 1, remainder: tail - gap})
  } else {
    Ok({quotient: q, remainder: r + tail})
  }
}

pure rem_s64(a: Int, b: Int) -> Result[Int, Trap] {
  if b == 0 { Err(IntegerDivideByZero) } else if b == -1 { Ok(0) } else { Ok(a % b) }
}

# The integer part of a double as an integer type of `width` bits.
pure truncate(bits: Int, width: Int, signed: Bool) -> Result[Int, Trap] {
  match float.to_integer(bits, width, signed) {
    float.Whole(value) => Ok(value)
    float.NotANumber => Err(InvalidConversionToInteger)
    else => Err(IntegerOverflow)
  }
}

# Leading zero bits of the low `bits` bits of `value`.
pure count_leading(value: Int, bits: Int) -> Int {
  var rest = value.word_and(low_bits(bits))
  return bits when rest == 0

  var count = 0
  var width = bits / 2
  while width > 0 {
    let high = rest.word_shr(width)
    if high == 0 { count += width } else { rest = high }

    width = width / 2
  }

  count
}

pure count_trailing(value: Int, bits: Int) -> Int {
  let rest = value.word_and(low_bits(bits))
  return bits when rest == 0

  var tail = rest
  var count = 0
  var width = bits / 2
  while width > 0 {
    if tail.word_and(low_bits(width)) == 0 {
      count += width
      tail = tail.word_shr(width)
    }

    width = width / 2
  }

  count
}

pure count_ones(value: Int, bits: Int) -> Int {
  var count = 0
  var shift = 0
  while shift < bits {
    # 32 bits at a time, so that subtracting one cannot overflow.
    var rest = u32(value.word_shr(shift))
    while rest != 0 {
      rest = rest.word_and(rest - 1)
      count += 1
    }

    shift += 32
  }

  count
}

# Rotates the low `bits` bits of `value` left. The caller restores the sign of an i32.
pure rotate_left(value: Int, by: Int, bits: Int) -> Int {
  let word = value.word_and(low_bits(bits))
  let shift = by.word_and(bits - 1)
  return word when shift == 0

  word.word_shl(shift).word_or(word.word_shr(bits - shift))
}

# Unsigned greater-than for 64-bit patterns stored as signed Int.
pure ugt(a: Int, b: Int) -> Bool {
  if a >= 0 and b >= 0 { a > b } else if a < 0 and b < 0 { a > b } else if a < 0 and b >= 0 { true } else { false }
}

# Default value for a parameter/local of type `t`.
pure default_value(t: decode.ValType) -> Value {
  match t {
    decode.I32 => I32(0)
    decode.I64 => I64(0)
    decode.F32 => F32(0)
    decode.F64 => F64(0)
  }
}

pure bits_of(v: Value) -> Int {
  match v {
    I32(x) => x
    I64(x) => x
    F32(x) => x
    F64(x) => x
  }
}

pure pop_val(st: List[Value]) -> PopResult {
  if st.is_empty() {
    {stack: st, value: 0}
  } else {
    {stack: st[..st.len() - 1], value: bits_of(st[-1])}
  }
}

pure pop2(st: List[Value]) -> Pop2Result {
  let top = pop_val(st)
  let second = pop_val(top.stack)
  {stack: second.stack, a: second.value, b: top.value}
}

pure pop_span(st: List[Value]) -> Span {
  let top = pop_val(st)
  let rest = pop2(top.stack)
  {stack: rest.stack, to: u32(rest.a), from: u32(rest.b), count: u32(top.value)}
}

# Pops `types.len()` values from the top of `st`, ordered as `types`.
pure pop_typed_values(st: List[Value], types: List[decode.ValType]) -> List[Value] {
  var cur: List[Value] = st
  var results: List[Value] = []
  var r: Int = types.len() - 1
  while r >= 0 {
    let popped = pop_val(cur)
    results = [stack_value(popped.value, types[r])] + results
    cur = popped.stack
    r = r - 1
  }

  results
}

pure push_val(st: List[Value], v: Value) -> List[Value] {
  st + [v]
}

## Zero-filled memory of `pages` 64 KiB pages.
export pure empty_memory(pages: Int) -> Memory {
  {size: pages * 65536, chunks: {}}
}

# Pages a memory may grow to: its declared maximum, and never past MAX_PAGES,
# which bounds host allocation.
pure page_limit(m: decode.WasmModule) -> Int {
  return 0 when m.memories.is_empty()

  let memory = m.memories[0]
  if memory.flags == 1 and memory.max < MAX_PAGES { memory.max } else { MAX_PAGES }
}

# The value of a validated constant expression.
pure constant(init: List[decode.Instr]) -> Value {
  match init[0] {
    decode.I32Const(v) => I32(v)
    decode.I64Const(v) => I64(v)
    decode.F32Const(v) => F32(v)
    decode.F64Const(v) => F64(v)
    else => I32(0)
  }
}

# The table with `count` functions of a segment from `from` on in the slots from `to` on.
pure write_slots(table: Table, to: Int, funcs: List[Int], from: Int, count: Int) -> Table {
  var slots = table.slots
  for i in range(count) {
    let func = funcs[from + i]
    if func >= 0 { slots[to + i] = func } else if to + i in slots { slots = slots.remove(to + i) }
  }

  {size: table.size, slots: slots}
}

# The table with `count` slots of `source` copied to `to`. The two may be the same
# table and overlap, because `source` keeps the slots from before the copy.
pure copy_slots(table: Table, to: Int, source: Table, from: Int, count: Int) -> Table {
  var slots = table.slots
  for i in range(count) {
    if from + i in source.slots {
      slots[to + i] = source.slots[from + i]
    } else if to + i in slots {
      slots = slots.remove(to + i)
    }
  }

  {size: table.size, slots: slots}
}

pure fill_tables(m: decode.WasmModule) -> Result[List[Table], Trap] {
  var tables: List[Table] = [{size: table.min, slots: {}} for table in m.tables]
  for element in m.elements {
    continue when element.mode != .Active

    let base = bits_of(constant(element.offset)) |> u32(_)
    let table = tables[element.table]
    return Err(OutOfBoundsTableAccess) when element.funcs.len() > table.size - base

    tables[element.table] = write_slots(table, base, element.funcs, 0, element.funcs.len())
  }

  Ok(tables)
}

# Where a bulk write takes its bytes: one word repeated, a segment from an offset
# on, or the memory from an address on.
enum Source { Repeated(Int), Segment(Bytes, Int), Copied(Int) }

# `count` bytes of `data`, at most eight, as a little-endian word.
pure segment_word(data: Bytes, at: Int, count: Int) -> Int {
  return bytes.unpack_signed(data, at, 8, "little") ?? 0 when count == 8

  var word = 0
  for i in range(count) { word = word.word_or((data.byte_at(at + i) ?? 0).word_shl(i * 8)) }

  word
}

# The eight bytes at `addr`. Bytes past the end of memory read as zero.
pure memory_word(chunks: Map[Int, List[Int]], addr: Int) -> Int {
  let shift = addr % 8 * 8
  let word = if addr / 512 in chunks { chunks[addr / 512][addr % 512 / 8].word_shr(shift) } else { 0 }
  return word when shift == 0

  let next = addr + 8
  return word when next / 512 not in chunks

  word.word_or(chunks[next / 512][next % 512 / 8].word_shl(64 - shift))
}

# The memory after a bulk write of `count` bytes to `to`, one cell at a time. The
# caller checked the bounds. A copy may overlap: `chunks` keeps the bytes from before.
pure write_range(chunks: Map[Int, List[Int]], to: Int, count: Int, source: Source) -> Map[Int, List[Int]] {
  let zero = [0 for _ in range(64)]
  var written = chunks
  var done = 0
  while done < count {
    let addr = to + done
    let start = addr % 8
    let width = if count - done < 8 - start { count - done } else { 8 - start }
    let word = match source {
      Repeated(pattern) => pattern,
      Segment(data, from) => segment_word(data, from + done, width),
      Copied(from) => memory_word(chunks, from + done),
    }
    let mask = low_bits(width * 8)
    let bits = word.word_and(mask)
    let chunk = addr / 512
    # An absent chunk already reads as zero.
    if bits != 0 or chunk in written {
      if chunk not in written { written[chunk] = zero }

      let cell = addr % 512 / 8
      let kept = mask.word_shl(start * 8).word_xor(-1)
      written[chunk][cell] = written[chunk][cell].word_and(kept).word_or(bits.word_shl(start * 8))
    }

    done += width
  }

  written
}

pure fill_memory(m: decode.WasmModule, size: Int) -> Result[Map[Int, List[Int]], Trap] {
  var chunks: Map[Int, List[Int]] = {}
  for segment in m.data {
    continue when segment.mode != .Active

    let base = bits_of(constant(segment.offset)) |> u32(_)
    return Err(OutOfBoundsMemoryAccess) when segment.bytes.len() > size - base

    chunks = write_range(chunks, base, segment.bytes.len(), Segment(segment.bytes, 0))
  }

  Ok(chunks)
}

pure passive_segments(m: decode.WasmModule) -> Segments {
  {
    elements: [
      if e.mode == .Passive { e.funcs } else { [] }
      for e in m.elements
    ],
    data: [
      if d.mode == .Passive { d.bytes } else { b"" }
      for d in m.data
    ],
  }
}

## Validates a module and starts it: globals, element segments, data segments,
## then the start function with at most `fuel` instructions. Memory is refused
## above 1024 pages.
export pure instantiate(m: decode.WasmModule, fuel = 10000000) -> Result[Instance, StartError] {
  if let Err(e) = validate.validate_module(m) { return Err(Invalid(e)) }

  let pages = if m.memories.is_empty() { 0 } else { m.memories[0].min }
  return Err(Trapped(MemoryTooLarge)) when pages > MAX_PAGES

  let globals = [constant(global.init) for global in m.globals]
  var instance = Instance(module: m, memory: empty_memory(pages), globals:, segments: passive_segments(m))
  match fill_tables(m) {
    Ok(tables) => instance = {...instance, tables: tables}
    Err(t) => return Err(Trapped(t))
  }

  match fill_memory(m, pages * 65536) {
    Ok(chunks) => instance = {...instance, memory: {size: pages * 65536, chunks: chunks}}
    Err(t) => return Err(Trapped(t))
  }

  if let func = m.start {
    let result = execute(instance, func, [], fuel)
    if let t = result.trap { return Err(Trapped(t)) }

    instance = after(instance, result)
  }

  Ok(instance)
}

## The instance as a finished call left it: its memory, globals, tables and segments.
export pure after(instance: Instance, result: CallResult) -> Instance {
  {
    ...instance,
    memory: result.memory,
    globals: result.globals,
    tables: result.tables,
    segments: result.segments,
  }
}

pure find_export(m: decode.WasmModule, name: Str) -> Result[Int, Trap] {
  var i: Int = 0
  while i < m.exports.len() {
    if m.exports[i].name == name and m.exports[i].kind == .Func {
      return Ok(m.exports[i].index)
    }

    i = i + 1
  }

  Err(BadExport(name))
}

# Calls an exported function with `args`. Returns a CallResult.
## Calls an exported function with `args`. Returns a CallResult.
export pure call(inst: Instance, name: Str, args: List[Value], fuel: Int) -> CallResult {
  match find_export(inst.module, name) {
    Ok(idx) => invoke(inst, idx, args, fuel)
    Err(t) => halt(t, inst.memory.chunks, inst.memory.size, fuel, inst.globals, inst.tables, inst.segments)
  }
}

## Calls function `func` of the module by index. `args` must match its parameters in number and type.
export pure invoke(inst: Instance, func: Int, args: List[Value], fuel: Int) -> CallResult {
  if func < 0 or func >= inst.module.bodies.len() {
    return halt(
      BadFuncIndex(func),
      inst.memory.chunks,
      inst.memory.size,
      fuel,
      inst.globals,
      inst.tables,
      inst.segments,
    )
  }

  let params = inst.module.types[inst.module.func_types[func]].params
  if ! accepts(params, args) {
    return halt(BadArguments, inst.memory.chunks, inst.memory.size, fuel, inst.globals, inst.tables, inst.segments)
  }

  execute(inst, func, args, fuel)
}

pure type_of(v: Value) -> decode.ValType {
  match v {
    I32(_) => .I32
    I64(_) => .I64
    F32(_) => .F32
    F64(_) => .F64
  }
}

# An i32 is its sign-extended value and an f32 its 32 zero-extended bits, so
# other integers in those variants are not values.
pure in_range(v: Value) -> Bool {
  match v {
    I32(x) => x >= -2147483648 and x <= 2147483647
    F32(x) => x >= 0 and x <= 4294967295
    else => true
  }
}

pure accepts(params: List[decode.ValType], args: List[Value]) -> Bool {
  [type_of(v) for v in args] == params and (args |> all(in_range))
}

pure halt(
  t: Trap,
  chunks: Map[Int, List[Int]],
  size: Int,
  fuel: Int,
  globals: List[Value],
  tables: List[Table],
  segments: Segments,
) -> CallResult {
  {
    values: [],
    trap: t,
    memory: {size: size, chunks: chunks},
    fuel: fuel,
    globals: globals,
    tables: tables,
    segments: segments,
  }
}

# Arguments, then zero values for the declared locals.
pure entry_locals(body: decode.FuncBody, args: List[Value]) -> List[Value] {
  args + [default_value(t) for t in body.locals]
}

# Precomputes, for each instruction index, the index of the matching
# End (and Else, for If). Returns a list indexed by pc; -1 = none.
pure compute_ends(body: decode.FuncBody) -> List[Int] {
  var ends = []
  var i: Int = 0
  while i < body.instrs.len() {
    ends += [-1]
    i = i + 1
  }

  var stack = []
  var pc: Int = 0
  while pc < body.instrs.len() {
    match body.instrs[pc] {
      decode.Block(_) => stack = [@stack, pc]
      decode.Loop(_) => stack = [@stack, pc]
      decode.If(_) => stack = [@stack, pc]
      decode.End => {
        if ! stack.is_empty() {
          let top = stack[-1]
          ends[top] = pc
          stack = drop_last(stack)
        }
      }
      else => {}
    }

    pc = pc + 1
  }

  ends
}

pure compute_else(body: decode.FuncBody) -> List[Int] {
  var elses = []
  var i: Int = 0
  while i < body.instrs.len() {
    elses += [-1]
    i = i + 1
  }

  var stack = []
  var pc: Int = 0
  while pc < body.instrs.len() {
    match body.instrs[pc] {
      decode.Block(_) => stack = [@stack, pc]
      decode.Loop(_) => stack = [@stack, pc]
      decode.If(_) => stack = [@stack, pc]
      decode.Else => {
        if ! stack.is_empty() {
          let top = stack[-1]
          elses[top] = pc
        }
      }
      decode.End => if ! stack.is_empty() { stack = drop_last(stack) }
      else => {}
    }

    pc = pc + 1
  }

  elses
}

pure drop_last(st: List[Int]) -> List[Int] {
  st[..st.len() - 1]
}

const NOTHING = decode.FuncType(params: [], results: [])

# The values a block takes and leaves.
pure block_signature(m: decode.WasmModule, bt: decode.BlockType) -> decode.FuncType {
  match bt {
    decode.Empty => NOTHING
    decode.Val(t) => {params: [], results: [t]}
    decode.Type(index) => m.types[index]
  }
}

pure execute(inst: Instance, entry: Int, args: List[Value], fuel: Int) -> CallResult {
  let zero = [0 for _ in range(64)]
  var size = inst.memory.size
  let growth_limit = page_limit(inst.module)
  var globals = inst.globals
  var tables = inst.tables
  var segments = inst.segments
  var chunks = inst.memory.chunks
  var func = entry
  var body = inst.module.bodies[func]
  var ft = inst.module.types[inst.module.func_types[func]]
  var locals = entry_locals(body, args)
  var ends = compute_ends(body)
  var elses = compute_else(body)
  var stack: List[Value] = []
  var frames: List[Frame] = []
  var callers: List[Caller] = []
  var pc: Int = 0
  var remaining: Int = fuel
  # Set by an instruction arm and carried out after the match.
  var returning = false
  var branch = -1
  var callee = -1
  var load = -1
  var store_width = 0
  var offset = 0
  while pc < body.instrs.len() {
    guard remaining > 0 else {
      return halt(FuelExhausted, chunks, size, remaining, globals, tables, segments)
    }

    remaining = remaining - 1
    let ins = body.instrs[pc]
    match ins {
      decode.Unreachable => return halt(Unreachable, chunks, size, remaining, globals, tables, segments)
      decode.Nop => {}
      decode.Block(bt) => {
        let signature = block_signature(inst.module, bt)
        frames = frames + [
          {
            kind: 0,
            entry: pc,
            else_pc: -1,
            end_pc: ends[pc],
            height: stack.len() - signature.params.len(),
            params: signature.params,
            results: signature.results,
            skipped: false,
          },
        ]
      }
      decode.Loop(bt) => {
        let signature = block_signature(inst.module, bt)
        frames = frames + [
          {
            kind: 1,
            entry: pc,
            else_pc: -1,
            end_pc: ends[pc],
            height: stack.len() - signature.params.len(),
            params: signature.params,
            results: signature.results,
            skipped: false,
          },
        ]
      }
      decode.If(bt) => {
        let popped = pop_val(stack)
        stack = popped.stack
        let signature = block_signature(inst.module, bt)
        if popped.value == 0 {
          let target: Int = if elses[pc] >= 0 { elses[pc] + 1 } else { ends[pc] }
          frames = frames + [
            {
              kind: 2,
              entry: pc,
              else_pc: elses[pc],
              end_pc: ends[pc],
              height: stack.len() - signature.params.len(),
              params: signature.params,
              results: signature.results,
              skipped: true,
            },
          ]
          pc = target - 1
        } else {
          frames = frames + [
            {
              kind: 2,
              entry: pc,
              else_pc: elses[pc],
              end_pc: ends[pc],
              height: stack.len() - signature.params.len(),
              params: signature.params,
              results: signature.results,
              skipped: false,
            },
          ]
        }
      }
      decode.Else => {
        if ! frames.is_empty() {
          let f: Frame = frames[-1]
          pc = f.end_pc - 1
        }
      }
      decode.End => {
        if ! frames.is_empty() {
          let f: Frame = frames[-1]
          frames = drop_last_frames(frames)
          stack = keep_results(stack, f.height, f.results)
        } else {
          returning = true
        }
      }
      decode.Br(d) => {
        return halt(BadLocalIndex(d), chunks, size, remaining, globals, tables, segments) when d < 0
        branch = d
      }
      decode.BrIf(d) => {
        return halt(BadLocalIndex(d), chunks, size, remaining, globals, tables, segments) when d < 0
        let popped = pop_val(stack)
        stack = popped.stack
        branch = d when popped.value != 0
      }
      decode.Return => returning = true
      decode.Call(idx) => {
        if idx < 0 or idx >= inst.module.bodies.len() {
          return halt(BadFuncIndex(idx), chunks, size, remaining, globals, tables, segments)
        }

        callee = idx
      }
      decode.Drop => stack = pop_val(stack).stack
      decode.Select => {
        return halt(Unreachable, chunks, size, remaining, globals, tables, segments) when stack.len() < 3
        let chosen = if bits_of(stack[-1]) != 0 { stack[-3] } else { stack[-2] }
        stack = stack[..stack.len() - 3] + [chosen]
      }
      decode.LocalGet(idx) => {
        let local_idx = idx
        if local_idx < 0 or local_idx >= locals.len() {
          return halt(BadLocalIndex(local_idx), chunks, size, remaining, globals, tables, segments)
        }

        stack = push_val(stack, locals[local_idx])
      }
      decode.LocalSet(idx) => {
        let local_idx = idx
        if local_idx < 0 or local_idx >= locals.len() {
          return halt(BadLocalIndex(local_idx), chunks, size, remaining, globals, tables, segments)
        }

        return halt(Unreachable, chunks, size, remaining, globals, tables, segments) when stack.is_empty()
        locals[local_idx] = stack[-1]
        stack = stack[..stack.len() - 1]
      }
      decode.LocalTee(idx) => {
        let local_idx = idx
        if local_idx < 0 or local_idx >= locals.len() {
          return halt(BadLocalIndex(local_idx), chunks, size, remaining, globals, tables, segments)
        }

        return halt(Unreachable, chunks, size, remaining, globals, tables, segments) when stack.is_empty()
        locals[local_idx] = stack[-1]
      }
      decode.GlobalGet(idx) => stack = push_val(stack, globals[idx])
      decode.GlobalSet(idx) => {
        globals[idx] = stack[-1]
        stack = stack[..stack.len() - 1]
      }
      decode.I32Const(v) => stack = push_val(stack, I32(v))
      decode.I64Const(v) => stack = push_val(stack, I64(v))
      decode.F32Const(v) => stack = push_val(stack, F32(v))
      decode.F64Const(v) => stack = push_val(stack, F64(v))
      decode.I32Load(arg) => {
        offset = arg.offset
        load = 0
      }
      decode.I32Load8U(arg) => {
        offset = arg.offset
        load = 1
      }
      decode.I32Load8S(arg) => {
        offset = arg.offset
        load = 2
      }
      decode.I32Load16U(arg) => {
        offset = arg.offset
        load = 3
      }
      decode.I32Load16S(arg) => {
        offset = arg.offset
        load = 4
      }
      decode.I64Load(arg) => {
        offset = arg.offset
        load = 5
      }
      decode.I64Load8U(arg) => {
        offset = arg.offset
        load = 6
      }
      decode.I64Load8S(arg) => {
        offset = arg.offset
        load = 7
      }
      decode.I64Load16U(arg) => {
        offset = arg.offset
        load = 8
      }
      decode.I64Load16S(arg) => {
        offset = arg.offset
        load = 9
      }
      decode.I64Load32U(arg) => {
        offset = arg.offset
        load = 10
      }
      decode.I64Load32S(arg) => {
        offset = arg.offset
        load = 11
      }
      decode.F32Load(arg) => {
        offset = arg.offset
        load = 12
      }
      decode.F64Load(arg) => {
        offset = arg.offset
        load = 13
      }
      decode.I32Store(arg) => {
        offset = arg.offset
        store_width = 4
      }
      decode.I32Store8(arg) => {
        offset = arg.offset
        store_width = 1
      }
      decode.I32Store16(arg) => {
        offset = arg.offset
        store_width = 2
      }
      decode.I64Store(arg) => {
        offset = arg.offset
        store_width = 8
      }
      decode.I64Store8(arg) => {
        offset = arg.offset
        store_width = 1
      }
      decode.I64Store16(arg) => {
        offset = arg.offset
        store_width = 2
      }
      decode.I64Store32(arg) => {
        offset = arg.offset
        store_width = 4
      }
      decode.F32Store(arg) => {
        offset = arg.offset
        store_width = 4
      }
      decode.F64Store(arg) => {
        offset = arg.offset
        store_width = 8
      }
      decode.I32Add => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(p.a + p.b)))
      }
      decode.I32Sub => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(p.a - p.b)))
      }
      decode.I32Mul => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(p.a * p.b)))
      }
      decode.I32DivS => {
        let p = pop2(stack)
        match div_s32(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I32(v))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I32DivU => {
        let p = pop2(stack)
        match div_u32(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I32(v))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I32RemS => {
        let p = pop2(stack)
        match rem_s32(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I32(v))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I32RemU => {
        let p = pop2(stack)
        match rem_u32(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I32(v))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I32And => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(p.a.word_and(p.b))))
      }
      decode.I32Or => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(p.a.word_or(p.b))))
      }
      decode.I32Xor => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(p.a.word_xor(p.b))))
      }
      decode.I32Shl => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(p.a.word_shl(p.b.word_and(31)))))
      }
      decode.I32ShrS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(p.a.word_sar(p.b.word_and(31)))))
      }
      decode.I32ShrU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(u32(p.a).word_shr(p.b.word_and(31)))))
      }
      decode.I32Eq => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a == p.b { 1 } else { 0 }))
      }
      decode.I32Ne => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a != p.b { 1 } else { 0 }))
      }
      decode.I32LtS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a < p.b { 1 } else { 0 }))
      }
      decode.I32LtU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if u32(p.a) < u32(p.b) { 1 } else { 0 }))
      }
      decode.I32GtS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a > p.b { 1 } else { 0 }))
      }
      decode.I32GtU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if u32(p.a) > u32(p.b) { 1 } else { 0 }))
      }
      decode.I32LeS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a <= p.b { 1 } else { 0 }))
      }
      decode.I32LeU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if u32(p.a) <= u32(p.b) { 1 } else { 0 }))
      }
      decode.I32GeS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a >= p.b { 1 } else { 0 }))
      }
      decode.I32GeU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if u32(p.a) >= u32(p.b) { 1 } else { 0 }))
      }
      decode.I32Eqz => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(if p.value == 0 { 1 } else { 0 }))
      }
      decode.I64Add => {
        let p = pop2(stack)
        let a = halves(p.a)
        let b = halves(p.b)
        stack = push_val(p.stack, I64(combine(a.hi + b.hi, a.lo + b.lo)))
      }
      decode.I64Sub => {
        let p = pop2(stack)
        let a = halves(p.a)
        let b = halves(p.b)
        stack = push_val(p.stack, I64(combine(a.hi - b.hi, a.lo - b.lo)))
      }
      decode.I64Mul => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(multiply64(p.a, p.b)))
      }
      decode.I64DivS => {
        let p = pop2(stack)
        match div_s64(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I64(v))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I64DivU => {
        let p = pop2(stack)
        match divide_unsigned(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I64(v.quotient))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I64RemS => {
        let p = pop2(stack)
        match rem_s64(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I64(v))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I64RemU => {
        let p = pop2(stack)
        match divide_unsigned(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I64(v.remainder))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I64And => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(p.a.word_and(p.b)))
      }
      decode.I64Or => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(p.a.word_or(p.b)))
      }
      decode.I64Xor => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(p.a.word_xor(p.b)))
      }
      decode.I64Shl => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(p.a.word_shl(p.b.word_and(63))))
      }
      decode.I64ShrS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(p.a.word_sar(p.b.word_and(63))))
      }
      decode.I64ShrU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(p.a.word_shr(p.b.word_and(63))))
      }
      decode.I64Eq => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a == p.b { 1 } else { 0 }))
      }
      decode.I64Ne => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a != p.b { 1 } else { 0 }))
      }
      decode.I64LtS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a < p.b { 1 } else { 0 }))
      }
      decode.I64LtU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if ugt(p.b, p.a) { 1 } else { 0 }))
      }
      decode.I64GtS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a > p.b { 1 } else { 0 }))
      }
      decode.I64GtU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if ugt(p.a, p.b) { 1 } else { 0 }))
      }
      decode.I64LeS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a <= p.b { 1 } else { 0 }))
      }
      decode.I64LeU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if ! ugt(p.a, p.b) { 1 } else { 0 }))
      }
      decode.I64GeS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if p.a >= p.b { 1 } else { 0 }))
      }
      decode.I64GeU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(if ! ugt(p.b, p.a) { 1 } else { 0 }))
      }
      decode.I64Eqz => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(if p.value == 0 { 1 } else { 0 }))
      }
      decode.F32Add => {
        let p = pop2(stack)
        stack = push_val(p.stack, F32(float.arithmetic(.Add, p.a, p.b, true)))
      }
      decode.F32Sub => {
        let p = pop2(stack)
        stack = push_val(p.stack, F32(float.arithmetic(.Sub, p.a, p.b, true)))
      }
      decode.F32Mul => {
        let p = pop2(stack)
        stack = push_val(p.stack, F32(float.arithmetic(.Mul, p.a, p.b, true)))
      }
      decode.F32Div => {
        let p = pop2(stack)
        stack = push_val(p.stack, F32(float.arithmetic(.Div, p.a, p.b, true)))
      }
      decode.F32Min => {
        let p = pop2(stack)
        stack = push_val(p.stack, F32(float.least(p.a, p.b, true)))
      }
      decode.F32Max => {
        let p = pop2(stack)
        stack = push_val(p.stack, F32(float.greatest(p.a, p.b, true)))
      }
      decode.F32Abs => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.absolute(p.value, true)))
      }
      decode.F32Neg => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.negate(p.value, true)))
      }
      decode.F64Add => {
        let p = pop2(stack)
        stack = push_val(p.stack, F64(float.arithmetic(.Add, p.a, p.b, false)))
      }
      decode.F64Sub => {
        let p = pop2(stack)
        stack = push_val(p.stack, F64(float.arithmetic(.Sub, p.a, p.b, false)))
      }
      decode.F64Mul => {
        let p = pop2(stack)
        stack = push_val(p.stack, F64(float.arithmetic(.Mul, p.a, p.b, false)))
      }
      decode.F64Div => {
        let p = pop2(stack)
        stack = push_val(p.stack, F64(float.arithmetic(.Div, p.a, p.b, false)))
      }
      decode.F64Min => {
        let p = pop2(stack)
        stack = push_val(p.stack, F64(float.least(p.a, p.b, false)))
      }
      decode.F64Max => {
        let p = pop2(stack)
        stack = push_val(p.stack, F64(float.greatest(p.a, p.b, false)))
      }
      decode.F64Abs => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.absolute(p.value, false)))
      }
      decode.F64Neg => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.negate(p.value, false)))
      }
      decode.I32WrapI64 => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(s32(p.value)))
      }
      decode.I32TruncF32S => {
        let p = pop_val(stack)
        match truncate(float.widen(p.value), 32, true) {
          Ok(v) => stack = push_val(p.stack, I32(s32(v)))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I32TruncF32U => {
        let p = pop_val(stack)
        match truncate(float.widen(p.value), 32, false) {
          Ok(v) => stack = push_val(p.stack, I32(s32(v)))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I32TruncF64S => {
        let p = pop_val(stack)
        match truncate(p.value, 32, true) {
          Ok(v) => stack = push_val(p.stack, I32(s32(v)))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I32TruncF64U => {
        let p = pop_val(stack)
        match truncate(p.value, 32, false) {
          Ok(v) => stack = push_val(p.stack, I32(s32(v)))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I64ExtendI32S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(p.value))
      }
      decode.I64ExtendI32U => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(u32(p.value)))
      }
      decode.I64TruncF32S => {
        let p = pop_val(stack)
        match truncate(float.widen(p.value), 64, true) {
          Ok(v) => stack = push_val(p.stack, I64(v))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I64TruncF32U => {
        let p = pop_val(stack)
        match truncate(float.widen(p.value), 64, false) {
          Ok(v) => stack = push_val(p.stack, I64(v))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I64TruncF64S => {
        let p = pop_val(stack)
        match truncate(p.value, 64, true) {
          Ok(v) => stack = push_val(p.stack, I64(v))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I64TruncF64U => {
        let p = pop_val(stack)
        match truncate(p.value, 64, false) {
          Ok(v) => stack = push_val(p.stack, I64(v))
          Err(t) => return halt(t, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.F32ConvertI32S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.from_integer(p.value, true, true)))
      }
      decode.F32ConvertI32U => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.from_integer(u32(p.value), true, true)))
      }
      decode.F32ConvertI64S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.from_integer(p.value, true, true)))
      }
      decode.F32ConvertI64U => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.from_integer(p.value, false, true)))
      }
      decode.F64ConvertI32S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.from_integer(p.value, true, false)))
      }
      decode.F64ConvertI32U => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.from_integer(u32(p.value), true, false)))
      }
      decode.F64ConvertI64S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.from_integer(p.value, true, false)))
      }
      decode.F64ConvertI64U => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.from_integer(p.value, false, false)))
      }
      decode.F32DemoteF64 => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.demote(p.value)))
      }
      decode.F64PromoteF32 => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.promote(p.value)))
      }
      decode.I32ReinterpretF32 => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(s32(p.value)))
      }
      decode.F32ReinterpretI32 => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(u32(p.value)))
      }
      decode.I64ReinterpretF64 => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(p.value))
      }
      decode.F64ReinterpretI64 => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(p.value))
      }
      decode.I32Extend8S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(sign_extend(p.value, 8)))
      }
      decode.I32Extend16S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(sign_extend(p.value, 16)))
      }
      decode.I64Extend8S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(sign_extend(p.value, 8)))
      }
      decode.I64Extend16S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(sign_extend(p.value, 16)))
      }
      decode.I64Extend32S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(sign_extend(p.value, 32)))
      }
      decode.MemorySize => stack = push_val(stack, I32(size / 65536))
      decode.MemoryGrow => {
        let popped = pop_val(stack)
        let pages = size / 65536
        let wanted = pages + u32(popped.value)
        if wanted <= growth_limit {
          size = wanted * 65536
          stack = push_val(popped.stack, I32(pages))
        } else {
          stack = push_val(popped.stack, I32(-1))
        }
      }
      decode.BrTable(targets, default) => {
        let popped = pop_val(stack)
        stack = popped.stack
        let index = u32(popped.value)
        branch = if index < targets.len() { targets[index] } else { default }
      }
      decode.CallIndirect(type_index, table_index) => {
        let popped = pop_val(stack)
        stack = popped.stack
        let index = u32(popped.value)
        let table = tables[table_index]
        return halt(UndefinedElement, chunks, size, remaining, globals, tables, segments) when index >= table.size
        return halt(UninitializedElement, chunks, size, remaining, globals, tables, segments) when index not in table.slots
        callee = table.slots[index]
        if inst.module.types[inst.module.func_types[callee]] != inst.module.types[type_index] {
          return halt(IndirectCallTypeMismatch, chunks, size, remaining, globals, tables, segments)
        }
      }
      decode.I32Clz => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(count_leading(p.value, 32)))
      }
      decode.I32Ctz => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(count_trailing(p.value, 32)))
      }
      decode.I32Popcnt => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(count_ones(p.value, 32)))
      }
      decode.I32Rotl => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(rotate_left(p.a, p.b, 32))))
      }
      decode.I32Rotr => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(s32(rotate_left(p.a, 32 - p.b.word_and(31), 32))))
      }
      decode.I64Clz => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(count_leading(p.value, 64)))
      }
      decode.I64Ctz => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(count_trailing(p.value, 64)))
      }
      decode.I64Popcnt => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(count_ones(p.value, 64)))
      }
      decode.I64Rotl => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(rotate_left(p.a, p.b, 64)))
      }
      decode.I64Rotr => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(rotate_left(p.a, 64 - p.b.word_and(63), 64)))
      }
      decode.F32Eq => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, true)
        stack = push_val(p.stack, I32(if order == .Equal { 1 } else { 0 }))
      }
      decode.F32Ne => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, true)
        stack = push_val(p.stack, I32(if order != .Equal { 1 } else { 0 }))
      }
      decode.F32Lt => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, true)
        stack = push_val(p.stack, I32(if order == .Less { 1 } else { 0 }))
      }
      decode.F32Gt => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, true)
        stack = push_val(p.stack, I32(if order == .Greater { 1 } else { 0 }))
      }
      decode.F32Le => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, true)
        stack = push_val(p.stack, I32(if order == .Less or order == .Equal { 1 } else { 0 }))
      }
      decode.F32Ge => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, true)
        stack = push_val(p.stack, I32(if order == .Greater or order == .Equal { 1 } else { 0 }))
      }
      decode.F64Eq => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, false)
        stack = push_val(p.stack, I32(if order == .Equal { 1 } else { 0 }))
      }
      decode.F64Ne => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, false)
        stack = push_val(p.stack, I32(if order != .Equal { 1 } else { 0 }))
      }
      decode.F64Lt => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, false)
        stack = push_val(p.stack, I32(if order == .Less { 1 } else { 0 }))
      }
      decode.F64Gt => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, false)
        stack = push_val(p.stack, I32(if order == .Greater { 1 } else { 0 }))
      }
      decode.F64Le => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, false)
        stack = push_val(p.stack, I32(if order == .Less or order == .Equal { 1 } else { 0 }))
      }
      decode.F64Ge => {
        let p = pop2(stack)
        let order = float.compare(p.a, p.b, false)
        stack = push_val(p.stack, I32(if order == .Greater or order == .Equal { 1 } else { 0 }))
      }
      decode.F32Ceil => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.round_integral(p.value, .Up, true)))
      }
      decode.F32Floor => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.round_integral(p.value, .Down, true)))
      }
      decode.F32Trunc => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.round_integral(p.value, .Zero, true)))
      }
      decode.F32Nearest => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.round_integral(p.value, .Nearest, true)))
      }
      decode.F32Sqrt => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F32(float.square_root(p.value, true)))
      }
      decode.F32Copysign => {
        let p = pop2(stack)
        stack = push_val(p.stack, F32(float.copy_sign(p.a, p.b, true)))
      }
      decode.F64Ceil => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.round_integral(p.value, .Up, false)))
      }
      decode.F64Floor => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.round_integral(p.value, .Down, false)))
      }
      decode.F64Trunc => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.round_integral(p.value, .Zero, false)))
      }
      decode.F64Nearest => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.round_integral(p.value, .Nearest, false)))
      }
      decode.F64Sqrt => {
        let p = pop_val(stack)
        stack = push_val(p.stack, F64(float.square_root(p.value, false)))
      }
      decode.F64Copysign => {
        let p = pop2(stack)
        stack = push_val(p.stack, F64(float.copy_sign(p.a, p.b, false)))
      }
      decode.I32TruncSatF32S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(s32(float.saturate(float.widen(p.value), 32, true))))
      }
      decode.I32TruncSatF32U => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(s32(float.saturate(float.widen(p.value), 32, false))))
      }
      decode.I32TruncSatF64S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(s32(float.saturate(p.value, 32, true))))
      }
      decode.I32TruncSatF64U => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(s32(float.saturate(p.value, 32, false))))
      }
      decode.I64TruncSatF32S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(float.saturate(float.widen(p.value), 64, true)))
      }
      decode.I64TruncSatF32U => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(float.saturate(float.widen(p.value), 64, false)))
      }
      decode.I64TruncSatF64S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(float.saturate(p.value, 64, true)))
      }
      decode.I64TruncSatF64U => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(float.saturate(p.value, 64, false)))
      }
      decode.MemoryInit(index) => {
        let span = pop_span(stack)
        stack = span.stack
        let data = segments.data[index]
        let fits = span.to + span.count <= size and span.from + span.count <= data.len()
        return halt(OutOfBoundsMemoryAccess, chunks, size, remaining, globals, tables, segments) unless fits
        return halt(FuelExhausted, chunks, size, remaining, globals, tables, segments) when span.count / 8 > remaining
        remaining = remaining - span.count / 8
        chunks = write_range(chunks, span.to, span.count, Segment(data, span.from))
      }
      decode.DataDrop(index) => {
        var data = segments.data
        data[index] = b""
        segments = {elements: segments.elements, data: data}
      }
      decode.MemoryCopy => {
        let span = pop_span(stack)
        stack = span.stack
        let fits = span.to + span.count <= size and span.from + span.count <= size
        return halt(OutOfBoundsMemoryAccess, chunks, size, remaining, globals, tables, segments) unless fits
        return halt(FuelExhausted, chunks, size, remaining, globals, tables, segments) when span.count / 8 > remaining
        remaining = remaining - span.count / 8
        chunks = write_range(chunks, span.to, span.count, Copied(span.from))
      }
      decode.MemoryFill => {
        # The second operand is the byte to write.
        let span = pop_span(stack)
        stack = span.stack
        return halt(OutOfBoundsMemoryAccess, chunks, size, remaining, globals, tables, segments) when span.to + span.count > size
        return halt(FuelExhausted, chunks, size, remaining, globals, tables, segments) when span.count / 8 > remaining
        remaining = remaining - span.count / 8
        let pair = span.from.word_and(255) * 257
        let word = (pair * 65537).word_or((pair * 65537).word_shl(32))
        chunks = write_range(chunks, span.to, span.count, Repeated(word))
      }
      decode.TableInit(index, table_index) => {
        let span = pop_span(stack)
        stack = span.stack
        let funcs = segments.elements[index]
        let table = tables[table_index]
        let fits = span.to + span.count <= table.size and span.from + span.count <= funcs.len()
        return halt(OutOfBoundsTableAccess, chunks, size, remaining, globals, tables, segments) unless fits
        return halt(FuelExhausted, chunks, size, remaining, globals, tables, segments) when span.count > remaining
        remaining = remaining - span.count
        tables[table_index] = write_slots(table, span.to, funcs, span.from, span.count)
      }
      decode.ElemDrop(index) => {
        var elements = segments.elements
        elements[index] = []
        segments = {elements: elements, data: segments.data}
      }
      decode.TableCopy(to, from) => {
        let span = pop_span(stack)
        stack = span.stack
        let table = tables[to]
        let source = tables[from]
        let fits = span.to + span.count <= table.size and span.from + span.count <= source.size
        return halt(OutOfBoundsTableAccess, chunks, size, remaining, globals, tables, segments) unless fits
        return halt(FuelExhausted, chunks, size, remaining, globals, tables, segments) when span.count > remaining
        remaining = remaining - span.count
        tables[to] = copy_slots(table, span.to, source, span.from, span.count)
      }
    }

    if branch >= 0 {
      return halt(BadLocalIndex(branch), chunks, size, remaining, globals, tables, segments) when branch > frames.len()
      if branch == frames.len() {
        returning = true
      } else {
        let depth = frames.len() - 1 - branch
        let f: Frame = frames[depth]
        if f.kind == 1 {
          pc = f.entry - 1
          stack = if f.params.is_empty() {
            truncate_to(stack, f.height)
          } else {
            keep_results(stack, f.height, f.params)
          }
          frames = frames_up_to(frames, depth - 1)
        } else {
          pc = f.end_pc - 1
          stack = keep_results(stack, f.height, f.results)
          frames = frames_up_to(frames, depth)
        }
      }

      branch = -1
    } else if callee >= 0 {
      let cft = inst.module.types[inst.module.func_types[callee]]
      let cargs = pop_typed_values(stack, cft.params)
      stack = truncate_to(stack, stack.len() - cft.params.len())
      return halt(StackOverflow, chunks, size, remaining, globals, tables, segments) when callers.len() >= 64
      callers = callers + [
        {func: func, locals: locals, stack: stack, frames: frames, ends: ends, elses: elses, pc: pc},
      ]
      func = callee
      body = inst.module.bodies[func]
      ft = cft
      locals = entry_locals(body, cargs)
      ends = compute_ends(body)
      elses = compute_else(body)
      stack = []
      frames = []
      pc = -1
      callee = -1
    }

    if load >= 0 {
      let popped = pop_val(stack)
      let base = u32(popped.value)
      let width = load_size(load)
      return halt(OutOfBoundsMemoryAccess, chunks, size, remaining, globals, tables, segments) when offset > size - width - base
      let addr = base + offset

      # `chunks` is read here, not in a function: once it has been passed to one,
      # the next store walks every chunk (FEEDBACK.md, F12).
      let shift = addr % 8 * 8
      let chunk = addr / 512
      var word = if chunk in chunks { chunks[chunk][addr % 512 / 8].word_shr(shift) } else { 0 }
      if shift + width * 8 > 64 {
        let next = addr + 8
        let next_chunk = next / 512
        if next_chunk in chunks {
          word = word.word_or(chunks[next_chunk][next % 512 / 8].word_shl(64 - shift))
        }
      }

      stack = push_val(popped.stack, load_value(word, load))
      load = -1
    } else if store_width > 0 {
      let p = pop2(stack)
      stack = p.stack
      let base = u32(p.a)
      return halt(OutOfBoundsMemoryAccess, chunks, size, remaining, globals, tables, segments) when offset > size - store_width - base
      let addr = base + offset

      let shift = addr % 8 * 8
      let mask = low_bits(store_width * 8)
      let bits = p.b.word_and(mask)
      let chunk = addr / 512
      let cell = addr % 512 / 8
      if chunk not in chunks { chunks[chunk] = zero }
      let kept = mask.word_shl(shift).word_xor(-1)
      chunks[chunk][cell] = chunks[chunk][cell].word_and(kept).word_or(bits.word_shl(shift))
      # The part past the end of the cell goes into the low bits of the next one.
      let spill = shift + store_width * 8 - 64
      if spill > 0 {
        let next = addr + 8
        let next_chunk = next / 512
        let next_cell = next % 512 / 8
        if next_chunk not in chunks { chunks[next_chunk] = zero }
        let high = low_bits(spill).word_xor(-1)
        chunks[next_chunk][next_cell] = chunks[next_chunk][next_cell].word_and(high).word_or(bits.word_shr(64 - shift))
      }

      store_width = 0
    } else if returning {
      stack = pop_typed_values(stack, ft.results)
      if callers.is_empty() {
        return {
          values: stack,
          trap: null,
          memory: {size: size, chunks: chunks},
          fuel: remaining,
          globals: globals,
          tables: tables,
          segments: segments,
        }
      }

      let caller = callers[-1]
      callers = callers[..callers.len() - 1]
      func = caller.func
      body = inst.module.bodies[func]
      ft = inst.module.types[inst.module.func_types[func]]
      locals = caller.locals
      ends = caller.ends
      elses = caller.elses
      stack = caller.stack + stack
      frames = caller.frames
      pc = caller.pc
      returning = false
    }

    pc = pc + 1
  }

  halt(Unreachable, chunks, size, remaining, globals, tables, segments)
}

# Reconstructs a typed value from a bit pattern.
pure stack_value(bits: Int, t: decode.ValType) -> Value {
  match t {
    decode.I32 => I32(s32(bits))
    decode.I64 => I64(bits)
    decode.F32 => F32(u32(bits))
    decode.F64 => F64(bits)
  }
}

# Keeps the top `results.len()` values of `st` above `height` (block
# results), padding with defaults when the stack is short.
pure keep_results(st: List[Value], height: Int, results: List[decode.ValType]) -> List[Value] {
  var base: List[Value] = truncate_to(st, height)
  let available = if st.len() > height { st.len() - height } else { 0 }
  if available >= results.len() {
    let start = st.len() - results.len()
    var i: Int = 0
    while i < results.len() {
      base = base + [st[start + i]]
      i = i + 1
    }

    base
  } else {
    for r in results {
      base = push_val(base, default_value(r))
    }

    base
  }
}

pure truncate_to(st: List[Value], height: Int) -> List[Value] {
  if st.len() <= height { st } else { st[..height] }
}

pure drop_last_frames(fr: List[Frame]) -> List[Frame] {
  fr[..fr.len() - 1]
}

pure frames_up_to(fr: List[Frame], keep: Int) -> List[Frame] {
  if keep + 1 >= fr.len() { fr } else { fr[..keep + 1] }
}

pure load_size(mode: Int) -> Int {
  if mode == 0 or mode == 5 or mode == 12 or mode == 13 {
    if mode == 12 { 4 } else if mode == 13 { 8 } else if mode == 0 { 4 } else { 8 }
  } else if mode == 1 or mode == 2 or mode == 6 or mode == 7 {
    1
  } else if mode == 3 or mode == 4 or mode == 8 or mode == 9 {
    2
  } else {
    4
  }
}

# The word with its low `bits` bits set.
pure low_bits(bits: Int) -> Int {
  if bits == 64 { -1 } else { 1.word_shl(bits) - 1 }
}

pure load_value(word: Int, mode: Int) -> Value {
  let value = word.word_and(low_bits(load_size(mode) * 8))
  if mode == 0 {
    I32(s32(value))
  } else if mode == 1 {
    I32(s32(value))
  } else if mode == 2 {
    I32(sign_extend(value, 8))
  } else if mode == 3 {
    I32(s32(value))
  } else if mode == 4 {
    I32(sign_extend(value, 16))
  } else if mode == 5 {
    I64(value)
  } else if mode == 6 {
    I64(value)
  } else if mode == 7 {
    I64(sign_extend(value, 8))
  } else if mode == 8 {
    I64(value)
  } else if mode == 9 {
    I64(sign_extend(value, 16))
  } else if mode == 10 {
    I64(value)
  } else if mode == 11 {
    I64(sign_extend(value, 32))
  } else if mode == 12 {
    F32(u32(value))
  } else {
    F64(value)
  }
}
