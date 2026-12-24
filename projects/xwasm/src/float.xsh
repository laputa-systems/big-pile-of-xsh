##! IEEE-754 operations on bit patterns, as WebAssembly defines them. A double is
##! its 64-bit pattern in an Int; a single is its 32 bits, zero-extended. `single`
##! says which of the two an operand is. Every NaN result is the positive canonical one.

const FRACTION_64 = 4503599627370495
const INFINITY_64 = 9218868437227405312
const FRACTION_32 = 8388607
const INFINITY_32 = 2139095040
const NAN_32 = 2143289344
const NAN_64 = 9221120237041090560
const SIGN_32 = 2147483648
const SIGN_64 = -9223372036854775807 - 1

## The operations that round their result.
export enum Arithmetic { Add, Sub, Mul, Div }

## Where rounding to an integral value goes. `Nearest` takes the even one of two equally near.
export enum Rounding { Up, Down, Zero, Nearest }

## How two floats compare. Zeros are equal, and a NaN is unordered.
export enum Order { Less, Equal, Greater, Unordered }

## How a double converts to an integer type once its fraction is dropped.
export enum Conversion { Whole(Int), NotANumber, TooLow, TooHigh }

pure magnitude64(bits: Int) -> Int {
  bits.word_and(9223372036854775807)
}

## The double with the value of a single. The payload of a NaN is kept.
export pure widen(bits: Int) -> Int {
  let sign = bits.word_shr(31).word_shl(63)
  let exponent = bits.word_shr(23).word_and(255)
  var fraction = bits.word_and(FRACTION_32)
  return sign.word_or(INFINITY_64).word_or(fraction.word_shl(29)) when exponent == 255
  return sign.word_or((exponent + 896).word_shl(52)).word_or(fraction.word_shl(29)) when exponent > 0
  return sign when fraction == 0

  # A subnormal single is a normal double: move its leading one to bit 23.
  var scale = 897
  while fraction <= FRACTION_32 {
    fraction = fraction.word_shl(1)
    scale = scale - 1
  }

  sign.word_or(scale.word_shl(52)).word_or(fraction.word_and(FRACTION_32).word_shl(29))
}

## Converts a double to an integer type of `width` bits, 32 or 64. An unsigned
## result is its bit pattern, so a 64-bit one may be negative.
export pure to_integer(bits: Int, width: Int, signed: Bool) -> Conversion {
  let size = magnitude64(bits)
  return NotANumber when size > INFINITY_64

  let negative = bits < 0
  # The value is `significand` times two to the power of `exponent`.
  let exponent = size.word_shr(52) - 1075
  return Whole(0) when exponent < -52
  let beyond = if negative { TooLow } else { TooHigh }
  return beyond when exponent > 11

  let significand = size.word_and(FRACTION_64) + 4503599627370496
  let whole = if exponent < 0 { significand.word_shr(-exponent) } else { significand.word_shl(exponent) }
  if width == 64 {
    # As a signed Int, a magnitude of 2^63 or more is negative.
    return if negative { TooLow } else { Whole(whole) } unless signed
    return Whole(if negative { -whole } else { whole }) when whole >= 0
    return if negative and whole.word_shl(1) == 0 { Whole(whole) } else { beyond }
  }

  let limit = if ! signed { 4294967295 } else { 2147483647 }
  let fits = whole >= 0 and (if negative { signed and whole <= limit + 1 } else { whole <= limit })
  if fits { Whole(if negative { -whole } else { whole }) } else { beyond }
}

## Like `to_integer`, with zero for a NaN and the nearest limit for a value out of range.
export pure saturate(bits: Int, width: Int, signed: Bool) -> Int {
  match to_integer(bits, width, signed) {
    Whole(value) => value
    NotANumber => 0
    TooLow => if ! signed { 0 } else if width == 64 { -9223372036854775807 - 1 } else { -2147483648 }
    TooHigh => {
      if width == 64 {
        if signed { 9223372036854775807 } else { -1 }
      } else {
        if signed { 2147483647 } else { 4294967295 }
      }
    }
  }
}

# Packing always succeeds: the widths match and every Float has an encoding.
pure number(bits: Int, single: Bool) -> Float {
  if single {
    bytes.unpack_float(bytes.pack_le(bits, 4) ?? b"", 0, "binary32", "little") ?? 0.0
  } else {
    bytes.unpack_float(bytes.pack_signed(bits, 8, "little") ?? b"", 0, "binary64", "little") ?? 0.0
  }
}

# Rounds to the nearest value of the format, ties to even.
pure pattern(value: Float, single: Bool) -> Int {
  if single {
    bytes.unpack_le(bytes.pack_float(value, "binary32", "little") ?? b"", 4) ?? 0
  } else {
    bytes.unpack_signed(bytes.pack_float(value, "binary64", "little") ?? b"", 0, 8, "little") ?? 0
  }
}

## Adds, subtracts, multiplies or divides. A single is computed as a double and
## rounded again, which gives the same result as rounding once: a double has more
## than twice as many significant bits, plus two.
export pure arithmetic(op: Arithmetic, a: Int, b: Int, single: Bool) -> Int {
  let x = number(a, single)
  let y = number(b, single)
  let result = match op {
    Add => x + y,
    Sub => x - y,
    Mul => x * y,
    Div => x / y,
  }
  pattern(result, single)
}

## The square root, rounded once like the results of `arithmetic`.
export pure square_root(bits: Int, single: Bool) -> Int {
  # A negative operand other than zero has no root.
  return if single { NAN_32 } else { NAN_64 } when compare(bits, 0, single) == .Less

  number(bits, single).sqrt() |> pattern(_, single)
}

## Compares two floats of one format.
export pure compare(a: Int, b: Int, single: Bool) -> Order {
  let infinity = if single { INFINITY_32 } else { INFINITY_64 }
  let size_a = absolute(a, single)
  let size_b = absolute(b, single)
  return Unordered when size_a > infinity or size_b > infinity

  # Sizes are ordered like the values, so a negated size stands for a negative value.
  let x = if size_a == a { size_a } else { -size_a }
  let y = if size_b == b { size_b } else { -size_b }
  if x < y { Less } else if x == y { Equal } else { Greater }
}

## The lesser operand, where -0 is less than 0; a NaN when either operand is one.
export pure least(a: Int, b: Int, single: Bool) -> Int {
  match compare(a, b, single) {
    Less => a
    Greater => b
    Equal => a.word_or(b)
    Unordered => if single { NAN_32 } else { NAN_64 }
  }
}

## The greater operand, where 0 is greater than -0; a NaN when either operand is one.
export pure greatest(a: Int, b: Int, single: Bool) -> Int {
  match compare(a, b, single) {
    Less => b
    Greater => a
    Equal => a.word_and(b)
    Unordered => if single { NAN_32 } else { NAN_64 }
  }
}

## Clears the sign bit and changes no other, also of a NaN.
export pure absolute(bits: Int, single: Bool) -> Int {
  if single { bits.word_and(2147483647) } else { magnitude64(bits) }
}

## Flips the sign bit and changes no other, also of a NaN.
export pure negate(bits: Int, single: Bool) -> Int {
  bits.word_xor(if single { SIGN_32 } else { SIGN_64 })
}

## The first float with the sign bit of the second.
export pure copy_sign(bits: Int, from: Int, single: Bool) -> Int {
  absolute(bits, single).word_or(from.word_and(if single { SIGN_32 } else { SIGN_64 }))
}

pure round_double(bits: Int, mode: Rounding) -> Int {
  let size = magnitude64(bits)
  return NAN_64 when size > INFINITY_64

  # The value is `significand` times two to the power of `exponent`; from zero up it
  # has no fraction.
  let exponent = size.word_shr(52) - 1075
  return bits when exponent >= 0

  let negative = bits < 0
  var whole = 0
  # The dropped part and half a unit on one scale. Below one half, only zero or not matters.
  var dropped = if size == 0 { 0 } else { 1 }
  var half = 2
  if exponent >= -53 {
    let significand = size.word_and(FRACTION_64) + 4503599627370496
    whole = significand.word_shr(-exponent)
    dropped = significand - whole.word_shl(-exponent)
    half = 1.word_shl(-exponent - 1)
  }

  let away = match mode {
    Up => ! negative and dropped > 0,
    Down => negative and dropped > 0,
    Zero => false,
    Nearest => dropped > half or (dropped == half and whole % 2 == 1),
  }
  let result = if away { whole + 1 } else { whole }
  pattern(result.float(), false).word_or(bits.word_and(SIGN_64))
}

## Rounds to an integral value and keeps the sign of a zero.
export pure round_integral(bits: Int, mode: Rounding, single: Bool) -> Int {
  if single { widen(bits) |> round_double(_, mode) |> demote(_) } else { round_double(bits, mode) }
}

## The double with the value of a single.
export pure promote(bits: Int) -> Int {
  if absolute(bits, true) > INFINITY_32 { NAN_64 } else { widen(bits) }
}

## The single nearest to a double.
export pure demote(bits: Int) -> Int {
  number(bits, false) |> pattern(_, true)
}

## The float nearest to an integer of up to 64 bits. Without `signed`, `value` is
## the pattern of an unsigned one.
export pure from_integer(value: Int, signed: Bool, single: Bool) -> Int {
  # Halve a value of 2^63 or more; the lowest bit still says whether anything was dropped.
  let halved = ! signed and value < 0
  var whole = if halved { value.word_shr(1).word_or(value.word_and(1)) } else { value }
  # A double holds 53 bits. For a single, drop the lowest eleven bits first, and set
  # the one above them if any was set, so that rounding to a double changes nothing.
  if single and (whole >= 9007199254740992 or whole <= -9007199254740992) {
    let kept = whole.word_and(-2048)
    whole = if kept == whole { kept } else { kept.word_or(2048) }
  }

  pattern(if halved { whole.float() * 2.0 } else { whole.float() }, single)
}
