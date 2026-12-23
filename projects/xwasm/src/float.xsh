##! IEEE-754 operations on bit patterns, as WebAssembly defines them. A double is
##! its 64-bit pattern in an Int; a single is its 32 bits, zero-extended.

const FRACTION_64 = 4503599627370495
const INFINITY_64 = 9218868437227405312
const FRACTION_32 = 8388607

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
