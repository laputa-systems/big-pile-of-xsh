##! Reference interpreter for the scoped xwasm core.
##! Deterministic, fuel-bounded, no host access. Values are stored as
##! bit patterns in XSH Int: i32 values are sign-extended into 64
##! bits, i64 values are the raw 64-bit pattern, and f32/f64 values
##! are their IEEE-754 bit patterns (f32 zero-extended from 32 bits).
##! XSH integer arithmetic is checked, so every arithmetic operation
##! wraps explicitly into the 32- or 64-bit range before it is applied.

use decode
use validate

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
    Unsupported(Int),
    BadFuncIndex(Int),
    BadLocalIndex(Int),
    BadExport(Str),
    MemoryTooLarge,
}

# A runtime value: kind plus bit pattern.
## A runtime value: kind plus bit pattern.
export enum Value {
    I32(Int),
    I64(Int),
    F32(Int),
    F64(Int),
}

# A call result: values, or a trap (null trap means success).
## A call result: values, or a trap (null trap means success).
export type CallResult = {values: List[Value], trap: Trap?}

# Instance state: the decoded module plus one linear memory.
## Instance state: the decoded module plus one linear memory.
export type Instance = {module: decode.WasmModule, memory: List[Int]}

# Pop result: remaining stack and the popped bit pattern.
## Pop result: remaining stack and the popped bit pattern.
export type PopResult = {stack: List[Value], value: Int}

# Two-value pop: remaining stack, first operand (a) and second (b).
## Two-value pop: remaining stack, first operand (a) and second (b).
export type Pop2Result = {stack: List[Value], a: Int, b: Int}

# Control frame for structured instructions.
## Control frame for structured instructions.
export type Frame = {
  kind: Int,
  entry: Int,
  else_pc: Int,
  end_pc: Int,
  height: Int,
  results: List[decode.ValType],
  skipped: Bool,
}

# 2^n for 0 <= n <= 62.
pure pow2(n: Int) -> Int {
  var r: Int = 1
  var i: Int = 0
  while i < n {
    return -9223372036854775807 - 1 when i == 62

    r = r * 2
    i = i + 1
  }

  r
}

# Unsigned value modulo 2^bits, as a non-negative Int.
pure unsigned_mod(v: Int, bits: Int) -> Int {
  let m = pow2(bits)
  (v % m + m) % m
}

# The bit at position `i` (0 = least significant) of `v`.
pure bit_at(v: Int, i: Int) -> Int {
  var r: Int = v
  var k: Int = 0
  while k < i {
    r = r / 2
    k = k + 1
  }

  if r % 2 != 0 { 1 } else { 0 }
}

# Builds a 64-bit pattern from its bits.
pure bits_from(bits: List[Int]) -> Int {
  var r: Int = 0
  var i: Int = 0
  while i < bits.len() {
    if bits[i] == 1 {
      r = r + pow2(i)
    }

    i = i + 1
  }

  r
}

pure and_bits(a: Int, b: Int) -> Int {
  var i: Int = 0
  let bits = collect {
    while i < 64 {
      yield if bit_at(a, i) == 1 and bit_at(b, i) == 1 { 1 } else { 0 }
      i = i + 1
    }
  }

  bits_from(bits)
}

pure or_bits(a: Int, b: Int) -> Int {
  var i: Int = 0
  let bits = collect {
    while i < 64 {
      yield if bit_at(a, i) == 1 or bit_at(b, i) == 1 { 1 } else { 0 }
      i = i + 1
    }
  }

  bits_from(bits)
}

pure xor_bits(a: Int, b: Int) -> Int {
  var i: Int = 0
  let bits = collect {
    while i < 64 {
      yield if bit_at(a, i) != bit_at(b, i) { 1 } else { 0 }
      i = i + 1
    }
  }

  bits_from(bits)
}

# Converts a sign-extended 32-bit pattern to its 64-bit unsigned form.
pure u32(v: Int) -> Int {
  if v >= 0 { v } else { v + 4294967296 }
}

# Converts an arbitrary value to its canonical signed 32-bit form.
pure s32(v: Int) -> Int {
  let u = unsigned_mod(v, 32)
  if u >= 2147483648 { u - 4294967296 } else { u }
}

# Wraps a value to a signed 32-bit value (low 32 bits).
pure wrap_i32(v: Int) -> Int {
  s32(v)
}

# Sign-extends an n-bit value (n = 8, 16, or 32) to 64 bits.
pure sign_extend(v: Int, bits: Int) -> Int {
  let u = unsigned_mod(v, bits)
  if u >= pow2(bits - 1) { u - pow2(bits) } else { u }
}

# Shifts a 32-bit value left by `n` (mask 31), wrapping to 32 bits.
pure shl32(v: Int, n: Int) -> Int {
  let shift = unsigned_mod(n, 32)
  var r: Int = v
  var i: Int = 0
  while i < shift {
    r = r * 2
    i = i + 1
  }

  wrap_i32(r)
}

# Shifts a signed 32-bit value right arithmetically.
pure shr_s32(v: Int, n: Int) -> Int {
  let shift = unsigned_mod(n, 32)
  if shift == 0 {
    s32(v)
  } else {
    var r: Int = v
    var i: Int = 0
    while i < shift {
      r = r / 2
      if r < 0 { r = r - 1 }
      i = i + 1
    }

    s32(r)
  }
}

# Shifts a 32-bit value right logically.
pure shr_u32(v: Int, n: Int) -> Int {
  let shift = unsigned_mod(n, 32)
  var r: Int = u32(v)
  var i: Int = 0
  while i < shift {
    r = r / 2
    i = i + 1
  }

  s32(r)
}

# Shifts a 64-bit value left by `n` (mask 63).
pure shl64(v: Int, n: Int) -> Int {
  let shift = unsigned_mod(n, 64)
  var r: Int = v
  var i: Int = 0
  while i < shift {
    r = r * 2
    i = i + 1
  }

  r
}

# Shifts a signed 64-bit value right arithmetically.
pure shr_s64(v: Int, n: Int) -> Int {
  let shift = unsigned_mod(n, 64)
  if shift == 0 {
    v
  } else {
    var r: Int = v
    var i: Int = 0
    while i < shift {
      r = r / 2
      if r < 0 { r = r - 1 }
      i = i + 1
    }

    r
  }
}

# Shifts a 64-bit value right logically (unsigned).
pure shr_u64(v: Int, n: Int) -> Int {
  let shift = unsigned_mod(n, 64)
  var r: Int = v
  var i: Int = 0
  while i < shift {
    r = r / 2
    if r < 0 { r = r + 4611686018427387904 }
    i = i + 1
  }

  r
}

# Wasm arithmetic wraps modulo 2^64. Signed low halves keep all partial
# products representable. Subtracting the low half directly from INT_MAX
# could overflow, so compute its carry from the remainder.
type Halves = {hi: Int, lo: Int}

pure halves(value: Int) -> Halves {
  let lo = s32(value)
  let hi = value / 4294967296 + (value % 4294967296 - lo) / 4294967296
  {hi: hi, lo: lo}
}

pure combine(hi: Int, lo: Int) -> Int {
  let low = s32(lo) |> u32(_)
  let carry = (lo - low) / 4294967296
  s32(hi + carry) * 4294967296 + low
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
    Ok(wrap_i32(a / b))
  }
}

pure div_u32(a: Int, b: Int) -> Result[Int, Trap] {
  if u32(b) == 0 { Err(IntegerDivideByZero) } else { Ok(s32(u32(a) / u32(b))) }
}

pure rem_s32(a: Int, b: Int) -> Result[Int, Trap] {
  if b == 0 { Err(IntegerDivideByZero) } else { Ok(wrap_i32(a % b)) }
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
  let low = a - (-9223372036854775807 - 1)
  let half = 4611686018427387904 + low / 2
  let q = half / b * 2
  let r = half % b
  let tail = r + low % 2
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
    else => I32(0)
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
    var rest: List[Value] = []
    var i: Int = 0
    while i < st.len() - 1 {
      rest = rest + [st[i]]
      i = i + 1
    }

    {stack: rest, value: bits_of(st[-1])}
  }
}

pure pop2(st: List[Value]) -> Pop2Result {
  let top = pop_val(st)
  let second = pop_val(top.stack)
  {stack: second.stack, a: second.value, b: top.value}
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

# Instantiates a validated module. Memory starts zero-filled at the
# declared minimum, capped at 1024 pages to bound host allocation.
## Instantiates a validated module; memory is zero-filled at the declared minimum, capped at 1024 pages.
export pure instantiate(m: decode.WasmModule) -> Result[Instance, validate.ValidateError] {
  validate.validate_module(m)
  let memory = collect {
    if ! m.memories.is_empty() {
      let min_pages = m.memories[0].min
      fail .BadMemoryLimit when min_pages > 1024

      var i: Int = 0
      while i < min_pages * 65536 {
        yield 0
        i = i + 1
      }
    }
  }

  Ok({module: m, memory: memory})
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
    Ok(idx) => execute(inst, idx, args, fuel, 0)
    Err(t) => trap_result(t)
  }
}

pure trap_result(t: Trap) -> CallResult {
  {values: [], trap: t}
}

pure ok_result(values: List[Value]) -> CallResult {
  {values: values, trap: null}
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
  var i: Int = 0
  let out = collect {
    while i < st.len() - 1 {
      yield st[i]
      i = i + 1
    }
  }

  out
}

pure block_results(bt: decode.BlockType) -> List[decode.ValType] {
  match bt {
    decode.Empty => []
    decode.Val(t) => [t]
  }
}

pure execute(inst: Instance, func: Int, args: List[Value], fuel: Int, depth: Int) -> CallResult {
  return trap_result(StackOverflow) when depth > 64

  let body = inst.module.bodies[func]
  let ft = inst.module.types[inst.module.func_types[func]]
  var locals: List[Value] = []
  for a in args {
    locals = locals + [a]
  }

  var pi: Int = 0
  while pi < ft.params.len() and pi < args.len() {
    pi = pi + 1
  }

  while pi < ft.params.len() {
    locals = locals + [default_value(ft.params[pi])]
    pi = pi + 1
  }

  for t in body.locals {
    locals = locals + [default_value(t)]
  }

  let ends = compute_ends(body)
  let elses = compute_else(body)
  var memory: List[Int] = inst.memory
  var stack: List[Value] = []
  var frames: List[Frame] = []
  var pc: Int = 0
  var remaining: Int = fuel
  while pc < body.instrs.len() {
    guard remaining > 0 else {
      return trap_result(FuelExhausted)
    }

    remaining = remaining - 1
    let ins = body.instrs[pc]
    match ins {
      decode.Unreachable => return trap_result(Unreachable)
      decode.Nop => {}
      decode.Block(bt) => frames = frames + [
        {
          kind: 0,
          entry: pc,
          else_pc: -1,
          end_pc: ends[pc],
          height: stack.len(),
          results: block_results(bt),
          skipped: false,
        },
      ]
      decode.Loop(bt) => frames = frames + [
        {
          kind: 1,
          entry: pc,
          else_pc: -1,
          end_pc: ends[pc],
          height: stack.len(),
          results: block_results(bt),
          skipped: false,
        },
      ]
      decode.If(bt) => {
        let popped = pop_val(stack)
        stack = popped.stack
        if popped.value == 0 {
          let target: Int = if elses[pc] >= 0 { elses[pc] + 1 } else { ends[pc] }
          frames = frames + [
            {
              kind: 2,
              entry: pc,
              else_pc: elses[pc],
              end_pc: ends[pc],
              height: stack.len(),
              results: block_results(bt),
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
              height: stack.len(),
              results: block_results(bt),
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
          var results: List[Value] = []
          var r: Int = ft.results.len() - 1
          while r >= 0 {
            let popped = pop_val(stack)
            results = [stack_value(popped.value, ft.results[r])] + results
            stack = popped.stack
            r = r - 1
          }

          return ok_result(results)
        }
      }
      decode.Br(d) => {
        return trap_result(BadLocalIndex(d)) when d < 0 or d > frames.len()
        return ok_result(pop_typed_values(stack, ft.results)) when d == frames.len()

        let f: Frame = frames[frames.len() - 1 - d]
        if f.kind == 1 {
          pc = f.entry - 1
          stack = truncate_to(stack, f.height)
          frames = frames_up_to(frames, frames.len() - 2 - d)
        } else {
          pc = f.end_pc - 1
          stack = keep_results(stack, f.height, f.results)
          frames = frames_up_to(frames, frames.len() - 1 - d)
        }
      }
      decode.BrIf(d) => {
        let popped = pop_val(stack)
        stack = popped.stack
        return trap_result(BadLocalIndex(d)) when d < 0 or d > frames.len()
        if popped.value != 0 {
          return ok_result(pop_typed_values(stack, ft.results)) when d == frames.len()

          let f: Frame = frames[frames.len() - 1 - d]
          if f.kind == 1 {
            pc = f.entry - 1
            stack = truncate_to(stack, f.height)
            frames = frames_up_to(frames, frames.len() - 2 - d)
          } else {
            pc = f.end_pc - 1
            stack = keep_results(stack, f.height, f.results)
            frames = frames_up_to(frames, frames.len() - 1 - d)
          }
        }
      }
      decode.Return => {
        var results: List[Value] = []
        var r: Int = ft.results.len() - 1
        while r >= 0 {
          let popped = pop_val(stack)
          results = [stack_value(popped.value, ft.results[r])] + results
          stack = popped.stack
          r = r - 1
        }

        return ok_result(results)
      }
      decode.Call(idx) => {
        return trap_result(BadFuncIndex(idx)) when idx < 0 or idx >= inst.module.bodies.len()
        let cft = inst.module.types[inst.module.func_types[idx]]
        var cargs: List[Value] = []
        var a: Int = cft.params.len() - 1
        while a >= 0 {
          let popped = pop_val(stack)
          cargs = [stack_value(popped.value, cft.params[a])] + cargs
          stack = popped.stack
          a = a - 1
        }

        let sub = execute(inst, idx, cargs, remaining, depth + 1)
        match sub.trap {
          null => {
            for v in sub.values { stack = push_val(stack, v) }
            remaining = remaining - 1
          }
          else => return sub
        }
      }
      decode.Drop => stack = pop_val(stack).stack
      decode.Select => {
        return trap_result(Unreachable) when stack.len() < 3
        let chosen = if bits_of(stack[-1]) != 0 { stack[-3] } else { stack[-2] }
        stack = stack[..stack.len() - 3] + [chosen]
      }
      decode.LocalGet(idx) => {
        let local_idx = idx
        if local_idx < 0 or local_idx >= locals.len() { return trap_result(BadLocalIndex(local_idx)) }
        stack = push_val(stack, locals[local_idx])
      }
      decode.LocalSet(idx) => {
        let local_idx = idx
        if local_idx < 0 or local_idx >= locals.len() { return trap_result(BadLocalIndex(local_idx)) }
        return trap_result(Unreachable) when stack.is_empty()
        locals[local_idx] = stack[-1]
        stack = stack[..stack.len() - 1]
      }
      decode.LocalTee(idx) => {
        let local_idx = idx
        if local_idx < 0 or local_idx >= locals.len() { return trap_result(BadLocalIndex(local_idx)) }
        return trap_result(Unreachable) when stack.is_empty()
        locals[local_idx] = stack[-1]
      }
      decode.GlobalGet(_) => return trap_result(Unsupported(35))
      decode.GlobalSet(_) => return trap_result(Unsupported(36))
      decode.I32Const(v) => stack = push_val(stack, I32(v))
      decode.I64Const(v) => stack = push_val(stack, I64(v))
      decode.F32Const(v) => stack = push_val(stack, F32(v))
      decode.F64Const(v) => stack = push_val(stack, F64(v))
      decode.I32Load(arg) => {
        let r = mem_load(memory, stack, arg, 0)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I32Load8U(arg) => {
        let r = mem_load(memory, stack, arg, 1)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I32Load8S(arg) => {
        let r = mem_load(memory, stack, arg, 2)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I32Load16U(arg) => {
        let r = mem_load(memory, stack, arg, 3)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I32Load16S(arg) => {
        let r = mem_load(memory, stack, arg, 4)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Load(arg) => {
        let r = mem_load(memory, stack, arg, 5)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Load8U(arg) => {
        let r = mem_load(memory, stack, arg, 6)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Load8S(arg) => {
        let r = mem_load(memory, stack, arg, 7)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Load16U(arg) => {
        let r = mem_load(memory, stack, arg, 8)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Load16S(arg) => {
        let r = mem_load(memory, stack, arg, 9)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Load32U(arg) => {
        let r = mem_load(memory, stack, arg, 10)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Load32S(arg) => {
        let r = mem_load(memory, stack, arg, 11)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.F32Load(arg) => {
        let r = mem_load(memory, stack, arg, 12)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.F64Load(arg) => {
        let r = mem_load(memory, stack, arg, 13)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I32Store(arg) => {
        let r = mem_store(memory, stack, arg, 0)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I32Store8(arg) => {
        let r = mem_store(memory, stack, arg, 1)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I32Store16(arg) => {
        let r = mem_store(memory, stack, arg, 2)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Store(arg) => {
        let r = mem_store(memory, stack, arg, 3)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Store8(arg) => {
        let r = mem_store(memory, stack, arg, 4)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Store16(arg) => {
        let r = mem_store(memory, stack, arg, 5)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I64Store32(arg) => {
        let r = mem_store(memory, stack, arg, 6)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.F32Store(arg) => {
        let r = mem_store(memory, stack, arg, 7)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.F64Store(arg) => {
        let r = mem_store(memory, stack, arg, 8)
        memory = r.memory
        stack = r.stack
        return trap_result(r.trap ?? Unreachable) when r.trap != null
      }
      decode.I32Add => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(wrap_i32(p.a + p.b)))
      }
      decode.I32Sub => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(wrap_i32(p.a - p.b)))
      }
      decode.I32Mul => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(wrap_i32(p.a * p.b)))
      }
      decode.I32DivS => {
        let p = pop2(stack)
        match div_s32(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I32(v))
          Err(t) => return trap_result(t)
        }
      }
      decode.I32DivU => {
        let p = pop2(stack)
        match div_u32(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I32(v))
          Err(t) => return trap_result(t)
        }
      }
      decode.I32RemS => {
        let p = pop2(stack)
        match rem_s32(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I32(v))
          Err(t) => return trap_result(t)
        }
      }
      decode.I32RemU => {
        let p = pop2(stack)
        match rem_u32(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I32(v))
          Err(t) => return trap_result(t)
        }
      }
      decode.I32And => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(wrap_i32(and_bits(u32(p.a), u32(p.b)))))
      }
      decode.I32Or => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(wrap_i32(or_bits(u32(p.a), u32(p.b)))))
      }
      decode.I32Xor => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(wrap_i32(xor_bits(u32(p.a), u32(p.b)))))
      }
      decode.I32Shl => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(shl32(p.a, p.b)))
      }
      decode.I32ShrS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(shr_s32(p.a, p.b)))
      }
      decode.I32ShrU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I32(shr_u32(p.a, p.b)))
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
          Err(t) => return trap_result(t)
        }
      }
      decode.I64DivU => {
        let p = pop2(stack)
        match divide_unsigned(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I64(v.quotient))
          Err(t) => return trap_result(t)
        }
      }
      decode.I64RemS => {
        let p = pop2(stack)
        match rem_s64(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I64(v))
          Err(t) => return trap_result(t)
        }
      }
      decode.I64RemU => {
        let p = pop2(stack)
        match divide_unsigned(p.a, p.b) {
          Ok(v) => stack = push_val(p.stack, I64(v.remainder))
          Err(t) => return trap_result(t)
        }
      }
      decode.I64And => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(and_bits(p.a, p.b)))
      }
      decode.I64Or => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(or_bits(p.a, p.b)))
      }
      decode.I64Xor => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(xor_bits(p.a, p.b)))
      }
      decode.I64Shl => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(shl64(p.a, p.b)))
      }
      decode.I64ShrS => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(shr_s64(p.a, p.b)))
      }
      decode.I64ShrU => {
        let p = pop2(stack)
        stack = push_val(p.stack, I64(shr_u64(p.a, p.b)))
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
      decode.F32Add => return trap_result(Unsupported(146))
      decode.F32Sub => return trap_result(Unsupported(147))
      decode.F32Mul => return trap_result(Unsupported(148))
      decode.F32Div => return trap_result(Unsupported(149))
      decode.F32Min => return trap_result(Unsupported(150))
      decode.F32Max => return trap_result(Unsupported(151))
      decode.F32Abs => return trap_result(Unsupported(142))
      decode.F32Neg => return trap_result(Unsupported(143))
      decode.F64Add => return trap_result(Unsupported(160))
      decode.F64Sub => return trap_result(Unsupported(161))
      decode.F64Mul => return trap_result(Unsupported(162))
      decode.F64Div => return trap_result(Unsupported(163))
      decode.F64Min => return trap_result(Unsupported(164))
      decode.F64Max => return trap_result(Unsupported(165))
      decode.F64Abs => return trap_result(Unsupported(166))
      decode.F64Neg => return trap_result(Unsupported(167))
      decode.I32WrapI64 => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(wrap_i32(p.value)))
      }
      decode.I32TruncF32S => return trap_result(Unsupported(168))
      decode.I32TruncF32U => return trap_result(Unsupported(169))
      decode.I32TruncF64S => return trap_result(Unsupported(170))
      decode.I32TruncF64U => return trap_result(Unsupported(171))
      decode.I64ExtendI32S => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(p.value))
      }
      decode.I64ExtendI32U => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I64(u32(p.value)))
      }
      decode.I64TruncF32S => return trap_result(Unsupported(174))
      decode.I64TruncF32U => return trap_result(Unsupported(175))
      decode.I64TruncF64S => return trap_result(Unsupported(176))
      decode.I64TruncF64U => return trap_result(Unsupported(177))
      decode.F32ConvertI32S => return trap_result(Unsupported(178))
      decode.F32ConvertI32U => return trap_result(Unsupported(179))
      decode.F32ConvertI64S => return trap_result(Unsupported(180))
      decode.F32ConvertI64U => return trap_result(Unsupported(181))
      decode.F64ConvertI32S => return trap_result(Unsupported(182))
      decode.F64ConvertI32U => return trap_result(Unsupported(183))
      decode.F64ConvertI64S => return trap_result(Unsupported(184))
      decode.F64ConvertI64U => return trap_result(Unsupported(185))
      decode.F32DemoteF64 => return trap_result(Unsupported(186))
      decode.F64PromoteF32 => return trap_result(Unsupported(187))
      decode.I32ReinterpretF32 => {
        let p = pop_val(stack)
        stack = push_val(p.stack, I32(wrap_i32(p.value)))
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
      decode.MemorySize => stack = push_val(stack, I32(if memory.is_empty() { 0 } else { 1 }))
      decode.MemoryGrow => return trap_result(Unsupported(64))
    }

    pc = pc + 1
  }

  trap_result(Unreachable)
}

# Reconstructs a typed value from a bit pattern.
pure stack_value(bits: Int, t: decode.ValType) -> Value {
  match t {
    decode.I32 => I32(wrap_i32(bits))
    decode.I64 => I64(bits)
    decode.F32 => F32(unsigned_mod(bits, 32))
    decode.F64 => F64(bits)
    else => I32(0)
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
  var out: List[Value] = []
  var i: Int = 0
  while i < height and i < st.len() {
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

pure frames_up_to(fr: List[Frame], keep: Int) -> List[Frame] {
  var out: List[Frame] = []
  var i: Int = 0
  while i <= keep and i < fr.len() {
    out = out + [fr[i]]
    i = i + 1
  }

  out
}

## Memory operation result.
export type MemResult = {memory: List[Int], stack: List[Value], trap: Trap?}

pure mem_fail(memory: List[Int], stack: List[Value], t: Trap) -> MemResult {
  {memory: memory, stack: stack, trap: t}
}

pure mem_ok(memory: List[Int], stack: List[Value]) -> MemResult {
  {memory: memory, stack: stack, trap: null}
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

pure mem_load(memory: List[Int], stack: List[Value], arg: decode.MemArg, mode: Int) -> MemResult {
  let addr_popped = pop_val(stack)
  let addr = addr_popped.value + arg.offset
  let size = load_size(mode)
  if addr < 0 or addr + size > memory.len() {
    return mem_fail(memory, addr_popped.stack, OutOfBoundsMemoryAccess)
  }

  var value: Int = 0
  var k: Int = 0
  while k < size {
    value = value + memory[addr + k] * pow2(8 * k)
    k = k + 1
  }

  let result: Value = if mode == 0 {
    I32(wrap_i32(value))
  } else if mode == 1 {
    I32(wrap_i32(value))
  } else if mode == 2 {
    I32(sign_extend(value, 8))
  } else if mode == 3 {
    I32(wrap_i32(value))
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
    F32(unsigned_mod(value, 32))
  } else {
    F64(value)
  }
  mem_ok(memory, push_val(addr_popped.stack, result))
}

pure store_size(mode: Int) -> Int {
  if mode == 0 or mode == 3 {
    if mode == 0 { 4 } else { 8 }
  } else if mode == 1 or mode == 4 {
    1
  } else if mode == 2 or mode == 5 {
    2
  } else if mode == 6 {
    4
  } else if mode == 7 {
    4
  } else {
    8
  }
}

# Extracts byte `shift/8` from the unsigned view of `v`.
pure byte_at_shifted(v: Int, shift: Int) -> Int {
  var r: Int = v
  var i: Int = 0
  while i < shift {
    r = r / 2
    if r < 0 { r = r + 4611686018427387904 }
    i = i + 1
  }

  let u = unsigned_mod(r, 256)
  u
}

pure mem_store(memory: List[Int], stack: List[Value], arg: decode.MemArg, mode: Int) -> MemResult {
  let val_popped = pop_val(stack)
  let addr_popped = pop_val(val_popped.stack)
  let addr = addr_popped.value + arg.offset
  let size = store_size(mode)
  if addr < 0 or addr + size > memory.len() {
    return mem_fail(memory, addr_popped.stack, OutOfBoundsMemoryAccess)
  }

  var k: Int = 0
  let new_memory = collect {
    while k < memory.len() {
      if k >= addr and k < addr + size {
        let shift = 8 * (k - addr)
        yield byte_at_shifted(val_popped.value, shift)
      } else {
        yield memory[k]
      }

      k = k + 1
    }
  }

  mem_ok(new_memory, addr_popped.stack)
}
