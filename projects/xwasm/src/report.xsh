##! Prints results the way WABT's `wasm-interp --run-all-exports` does, so the
##! two outputs can be compared line by line.

use interp

pure unsigned64(bits: Int) -> Str {
  return f"{bits}" when bits >= 0

  let half = bits.word_shr(1)
  f"{half / 5}{half % 5 * 2 + bits.word_and(1)}"
}

## One result value. Integers are unsigned; floats are shown as raw bits, unlike WABT.
export pure value(v: interp.Value) -> Str {
  match v {
    interp.I32(x) => f"i32:{x.word_and(4294967295)}"
    interp.I64(x) => f"i64:{unsigned64(x)}"
    interp.F32(x) => f"f32-bits:{unsigned64(x)}"
    interp.F64(x) => f"f64-bits:{unsigned64(x)}"
  }
}

## The trap in WABT's words, without the address detail it adds to a memory trap.
export pure trap(t: interp.Trap) -> Str {
  match t {
    interp.Unreachable => "unreachable executed"
    interp.IntegerDivideByZero => "integer divide by zero"
    interp.IntegerOverflow => "integer overflow"
    interp.InvalidConversionToInteger => "invalid conversion to integer"
    interp.OutOfBoundsMemoryAccess => "out of bounds memory access"
    interp.StackOverflow => "call stack exhausted"
    interp.UndefinedElement => "undefined table index"
    interp.UninitializedElement => "uninitialized table element"
    interp.IndirectCallTypeMismatch => "indirect call signature mismatch"
    interp.OutOfBoundsTableAccess => "out of bounds table access"
    interp.FuelExhausted => "fuel exhausted"
    interp.BadArguments => "arguments do not match the function type"
    else => "invalid module state"
  }
}

## One output line for a finished call.
export pure line(name: Str, result: interp.CallResult) -> Str {
  if let t = result.trap { return f"{name}() => error: {trap(t)}" }
  return f"{name}() =>" when result.values.is_empty()

  f"{name}() => {[value(v) for v in result.values].join(", ")}"
}
