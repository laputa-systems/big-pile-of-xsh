##! LEB128 decoding and encoding for xwasm.
##! Unsigned and signed little-endian base-128 integers. Values are XSH
##! Int (signed 64-bit). XSH integer arithmetic is checked (overflow
##! traps), so LEB128 accumulation is done in unsigned-style form and
##! overflow is detected before any shift or multiply.

## Error kinds for LEB128 decoding.
export enum LebError { Truncated, Overflow(Int) }

## A decoded LEB128 value and the position just past it.
export type LebRead = {value: Int, next: Int}

pure byte_at(data: Bytes, pos: Int) -> Result[Int, LebError] {
  if data.byte_at(pos) == null {
    Err(Truncated)
  } else {
    Ok(data.byte_at(pos) ?? -1)
  }
}

## Decodes an unsigned LEB128 integer starting at `pos`.
## Returns the value and the next position. Rejects truncated input and
## encodings that need more than 64 bits (including a nonzero high bit
## beyond bit 63).
export pure decode_u(data: Bytes, pos: Int) -> Result[LebRead, LebError] {
  var result: Int = 0
  var shift: Int = 0
  var i: Int = pos
  loop {
    let b = byte_at(data, i)?
    i = i + 1
    let payload = b.bit_and(127)
    if shift > 56 {
      guard payload == 0 else {
        return Err(Overflow(shift))
      }
    } else {
      result = result + payload * pow2(shift)
    }

    shift = shift + 7
    break when b.bit_and(128) == 0

    return Err(Overflow(shift)) when shift > 63
  }

  Ok({value: result, next: i})
}

## Decodes an unsigned 32-bit integer starting at `pos`: at most five bytes,
## value at most 2^32 - 1.
export pure decode_u32(data: Bytes, pos: Int) -> Result[LebRead, LebError] {
  let read = decode_u(data, pos)?
  return Err(Overflow(32)) when read.next - pos > 5 or read.value > 4294967295

  Ok(read)
}

## Decodes a signed 32-bit integer starting at `pos`: at most five bytes,
## value from -2^31 to 2^31 - 1.
export pure decode_s32(data: Bytes, pos: Int) -> Result[LebRead, LebError] {
  let read = decode_s(data, pos)?
  return Err(Overflow(32)) when read.next - pos > 5 or read.value < -2147483648 or read.value > 2147483647

  Ok(read)
}

## Decodes a signed LEB128 integer starting at `pos`.
## Sign-extends from the final byte's sign bit. Rejects truncated input
## and encodings that need more than 64 bits.
export pure decode_s(data: Bytes, pos: Int) -> Result[LebRead, LebError] {
  var result: Int = 0
  var shift: Int = 0
  var i: Int = pos
  loop {
    let b = byte_at(data, i)?
    i = i + 1
    if shift == 63 {
      guard b == 0 or b == 127 else {
        return Err(Overflow(shift))
      }
      let high = if b == 127 { -9223372036854775807 - 1 } else { 0 }
      return Ok({value: result + high, next: i})
    }

    if b < 128 {
      let signed = if b >= 64 { b - 128 } else { b }
      return Ok({value: result + signed * pow2(shift), next: i})
    }

    result = result + b.bit_and(127) * pow2(shift)
    shift = shift + 7
  }
}

## Encodes `value` as unsigned LEB128. `value` must be in
## [0, 2^63 - 1]; negative values return Overflow.
export pure encode_u(value: Int) -> Result[Bytes, LebError] {
  guard value >= 0 else {
    return Err(Overflow(value))
  }

  var out = []
  var v: Int = value
  loop {
    guard v >= 128 else {
      out += [v]
      break
    }

    out += [v.bit_and(127) + 128]
    v = v / 128
  }

  if let Ok(b) = bytes.from_ints(out) {
    Ok(b)
  } else {
    Err(Overflow(value))
  }
}

## Encodes `value` as signed LEB128 with minimal length.
export pure encode_s(value: Int) -> Result[Bytes, LebError] {
  var v: Int = value
  let out = collect {
    loop {
      let byte = (v % 128 + 128) % 128
      v = (v - byte) / 128
      if (v == 0 and byte.bit_and(64) == 0) or (v == -1 and byte.bit_and(64) != 0) {
        yield byte
        break
      }

      yield byte + 128
    }
  }

  if let Ok(b) = bytes.from_ints(out) {
    Ok(b)
  } else {
    Err(Overflow(value))
  }
}

pure pow2(n: Int) -> Int {
  var r: Int = 1
  var i: Int = 0
  while i < n {
    r = r * 2
    i = i + 1
  }

  r
}
