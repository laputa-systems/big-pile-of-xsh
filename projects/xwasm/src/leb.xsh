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
    let payload: Int = b.bit_and(127)
    if shift > 56 {
      if payload != 0 {
        return Err(Overflow(shift))
      }
    } else {
      result = result + payload * pow2(shift)
    }

    shift = shift + 7
    if b.bit_and(128) == 0 {
      break
    }

    if shift > 63 {
      return Err(Overflow(shift))
    }
  }

  Ok({value: result, next: i})
}

## Decodes a signed LEB128 integer starting at `pos`.
## Sign-extends from the final byte's sign bit. Rejects truncated input
## and encodings that need more than 64 bits.
export pure decode_s(data: Bytes, pos: Int) -> Result[LebRead, LebError] {
  var result: Int = 0
  var shift: Int = 0
  var i: Int = pos
  var last: Int = 0
  loop {
    let b = byte_at(data, i)?
    last = b
    i = i + 1
    let payload: Int = b.bit_and(127)
    if shift > 56 {
      if payload != 0 {
        return Err(Overflow(shift))
      }
    } else {
      result = result + payload * pow2(shift)
    }

    shift = shift + 7
    if b.bit_and(128) == 0 {
      break
    }

    if shift > 63 {
      return Err(Overflow(shift))
    }
  }

  if shift < 64 and last.bit_and(64) != 0 {
    result = result - pow2(shift)
  }

  Ok({value: result, next: i})
}

## Encodes `value` as unsigned LEB128. `value` must be in
## [0, 2^63 - 1]; negative values return Overflow.
export pure encode_u(value: Int) -> Result[Bytes, LebError] {
  if value < 0 {
    return Err(Overflow(value))
  }

  var out: List[Int] = []
  var v: Int = value
  loop {
    if v < 128 {
      out = out + [v]
      break
    }

    out = out + [v.bit_and(127) + 128]
    v = v / 128
  }

  match bytes.from_ints(out) {
    Ok(b) => Ok(b)
    else => Err(Overflow(value))
  }
}

## Encodes `value` as signed LEB128 with minimal length.
export pure encode_s(value: Int) -> Result[Bytes, LebError] {
  var out: List[Int] = []
  var v: Int = value
  loop {
    let byte: Int = (v % 128 + 128) % 128
    v = (v - byte) / 128
    if (v == 0 and byte.bit_and(64) == 0) or (v == -1 and byte.bit_and(64) != 0) {
      out = out + [byte]
      break
    }

    out = out + [byte + 128]
  }

  match bytes.from_ints(out) {
    Ok(b) => Ok(b)
    else => Err(Overflow(value))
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
