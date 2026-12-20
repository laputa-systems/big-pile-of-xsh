##! Low-level little-endian integer and IEEE-754 binary64 codecs for xarrow.
## Floor division (round toward negative infinity).
export pure floor_div(a: Int, b: Int) -> Int {
  let q = a / b
  let r = a % b
  if r != 0 and (r < 0) != (b < 0) {
    q - 1
  } else {
    q
  }
}

## Remainder of floor division; result has the sign of the divisor.
export pure mod_floor(a: Int, b: Int) -> Int {
  let r = a % b
  if r != 0 and (r < 0) != (b < 0) {
    r + b
  } else {
    r
  }
}

## Integer power of two.
export pure pow2(n: Int) -> Int {
  var result = 1
  var i = 0
  while i < n {
    result = result * 2
    i = i + 1
  }

  result
}

## Read one byte, failing when out of range.
export pure byte_at(data: Bytes, index: Int) -> Result[Int, Error] {
  let value = data.byte_at(index)
  if value == null {
    Err(error.failure("byte offset out of range"))
  } else {
    Ok(value)
  }
}

## Pack a signed 32-bit integer little-endian.
export pure pack_int32_le(value: Int) -> Result[Bytes, Error] {
  if value < -2147483648 or value > 2147483647 {
    return Err(error.failure("int32 value out of range"))
  }

  var v = value
  var i = 0
  let out: List[Int] = collect {
    while i < 4 {
      yield mod_floor(v, 256)
      v = floor_div(v, 256)
      i = i + 1
    }
  }

  bytes.from_ints(out)
}

## Pack a signed 64-bit integer little-endian.
export pure pack_int64_le(value: Int) -> Result[Bytes, Error] {
  var v = value
  var i = 0
  let out: List[Int] = collect {
    while i < 8 {
      yield mod_floor(v, 256)
      v = floor_div(v, 256)
      i = i + 1
    }
  }

  bytes.from_ints(out)
}

## Pack an unsigned 32-bit integer little-endian.
export pure pack_u32_le(value: Int) -> Result[Bytes, Error] {
  if value < 0 or value > 4294967295 {
    return Err(error.failure("uint32 value out of range"))
  }

  var v = value
  var i = 0
  let out: List[Int] = collect {
    while i < 4 {
      yield mod_floor(v, 256)
      v = floor_div(v, 256)
      i = i + 1
    }
  }

  bytes.from_ints(out)
}

## Pack an unsigned 16-bit integer little-endian.
export pure pack_u16_le(value: Int) -> Result[Bytes, Error] {
  return Err(error.failure("uint16 value out of range")) when value < 0 or value > 65535

  var out = []
  out += [mod_floor(value, 256)]
  out += [floor_div(value, 256)]
  bytes.from_ints(out)
}

## Pack a signed 16-bit integer little-endian.
export pure pack_i16_le(value: Int) -> Result[Bytes, Error] {
  if value < -32768 or value > 32767 {
    return Err(error.failure("int16 value out of range"))
  }

  var out = []
  out += [mod_floor(value, 256)]
  out += [mod_floor(floor_div(value, 256), 256)]
  bytes.from_ints(out)
}

## Pack a boolean as one byte (0 or 1).
export pure pack_bool(value: Bool) -> Result[Bytes, Error] {
  bytes.from_ints(if value { [1] } else { [0] })
}

## Read a little-endian unsigned 32-bit integer at offset.
export pure unpack_u32_le(data: Bytes, offset: Int) -> Result[Int, Error] {
  if offset < 0 or offset + 4 > data.len() {
    return Err(error.failure("uint32 read out of range"))
  }

  let b0 = byte_at(data, offset)?
  let b1 = byte_at(data, offset + 1)?
  let b2 = byte_at(data, offset + 2)?
  let b3 = byte_at(data, offset + 3)?
  Ok(b0 + b1 * 256 + b2 * 65536 + b3 * 16777216)
}

## Read a little-endian unsigned 16-bit integer at offset.
export pure unpack_u16_le(data: Bytes, offset: Int) -> Result[Int, Error] {
  if offset < 0 or offset + 2 > data.len() {
    return Err(error.failure("uint16 read out of range"))
  }

  let b0 = byte_at(data, offset)?
  let b1 = byte_at(data, offset + 1)?
  Ok(b0 + b1 * 256)
}

## Read a little-endian signed 32-bit integer at offset.
export pure unpack_int32_le(data: Bytes, offset: Int) -> Result[Int, Error] {
  if offset < 0 or offset + 4 > data.len() {
    return Err(error.failure("int32 read out of range"))
  }

  let b0 = byte_at(data, offset)?
  let b1 = byte_at(data, offset + 1)?
  let b2 = byte_at(data, offset + 2)?
  let b3 = byte_at(data, offset + 3)?
  if b3 >= 128 {
    Ok(b0 + b1 * 256 + b2 * 65536 + (b3 - 256) * 16777216)
  } else {
    Ok(b0 + b1 * 256 + b2 * 65536 + b3 * 16777216)
  }
}

## Read a little-endian signed 64-bit integer at offset.
export pure unpack_int64_le(data: Bytes, offset: Int) -> Result[Int, Error] {
  if offset < 0 or offset + 8 > data.len() {
    return Err(error.failure("int64 read out of range"))
  }

  var low = 0
  var place = 1
  var i = 0
  while i < 7 {
    low = low + byte_at(data, offset + i)? * place
    place = place * 256
    i = i + 1
  }

  let top = byte_at(data, offset + 7)?
  if top >= 128 {
    Ok(low + (top - 256) * 72057594037927936)
  } else {
    Ok(low + top * 72057594037927936)
  }
}

## Read a little-endian signed 16-bit integer at offset.
export pure unpack_i16_le(data: Bytes, offset: Int) -> Result[Int, Error] {
  if offset < 0 or offset + 2 > data.len() {
    return Err(error.failure("int16 read out of range"))
  }

  let b0 = byte_at(data, offset)?
  let b1 = byte_at(data, offset + 1)?
  if b1 >= 128 {
    Ok(b0 + (b1 - 256) * 256)
  } else {
    Ok(b0 + b1 * 256)
  }
}

## Convert a Float to its IEEE-754 binary64 bit pattern as a signed Int.
export pure float_to_bits_i64(value: Float) -> Result[Int, Error] {
  guard value == value else {
    return Ok(9221120237041090560)
  }

  return Ok(9218868437227405312) when value > 1.7976931348623157e308

  return Ok(-4503599627370496) when value < -1.7976931348623157e308

  var sign = 0
  if value == 0.0 {
    if 1.0 / value < 0.0 {
      sign = 1
    }

    return Ok(-9223372036854775807 - 1) when sign == 1

    return Ok(0)
  }

  if value < 0.0 {
    sign = 1
  }

  let a = value.abs()
  var mant = a
  var e = 0
  while mant >= 2.0 {
    mant = mant / 2.0
    e = e + 1
  }

  while mant < 1.0 {
    mant = mant * 2.0
    e = e - 1
  }

  var exp_field = 0
  var frac = 0.0
  if e >= -1022 {
    exp_field = e + 1023
    frac = (mant - 1.0) * 4503599627370496.0
  } else {
    exp_field = 0
    var scale = 1.0
    var k = 0
    while k < 1074 + e {
      scale = scale * 2.0
      k = k + 1
    }

    frac = mant * scale
  }

  let frac_int = frac.floor()?
  let rest = exp_field * 4503599627370496 + frac_int
  if sign == 1 {
    Ok(rest - 9223372036854775807 - 1)
  } else {
    Ok(rest)
  }
}

## Convert an IEEE-754 binary64 bit pattern (signed Int) back to a Float.
export pure bits_to_float_i64(bits: Int) -> Result[Float, Error] {
  let sign = if bits < 0 { 1 } else { 0 }
  let exp_field = floor_div(bits, 4503599627370496) |> mod_floor(_, 2048)
  let frac = mod_floor(bits, 4503599627370496)
  if exp_field == 2047 {
    guard frac == 0 else {
      return Ok(0.0 / 0.0)
    }

    return Ok(-1.0 / 0.0) when sign == 1

    return Ok(1.0 / 0.0)
  }

  var value = 0.0
  if exp_field == 0 {
    value = frac.float()
    var i = 0
    while i < 1074 {
      value = value / 2.0
      i = i + 1
    }
  } else {
    value = 1.0 + frac.float() / 4503599627370496.0
    var shift = exp_field - 1023
    var i = 0
    if shift >= 0 {
      while i < shift {
        value = value * 2.0
        i = i + 1
      }
    } else {
      while i < -shift {
        value = value / 2.0
        i = i + 1
      }
    }
  }

  if sign == 1 {
    Ok(-value)
  } else {
    Ok(value)
  }
}

## Pack a Float as little-endian binary64 bytes.
export pure pack_float64_le(value: Float) -> Result[Bytes, Error] {
  let bits = float_to_bits_i64(value)?
  pack_int64_le(bits)
}

## Read a little-endian binary64 Float at offset.
export pure unpack_float64_le(data: Bytes, offset: Int) -> Result[Float, Error] {
  let bits = unpack_int64_le(data, offset)?
  bits_to_float_i64(bits)
}

## Encode a validity bitmap: bit i is 1 when valid[i] is true.
export pure encode_validity_bitmap(valid: List[Bool]) -> Result[Bytes, Error] {
  let byte_count = (valid.len() + 7) / 8
  var j = 0
  let out: List[Int] = collect {
    while j < byte_count {
      var byte = 0
      var bit = 0
      while bit < 8 {
        let index = j * 8 + bit
        if index < valid.len() and valid[index] {
          byte = byte + pow2(bit)
        }

        bit = bit + 1
      }

      yield byte
      j = j + 1
    }
  }

  bytes.from_ints(out)
}

## Decode a validity bitmap for length elements.
export pure decode_validity_bitmap(data: Bytes, length: Int) -> Result[List[Bool], Error] {
  guard length >= 0 else {
    return Err(error.failure("validity length is negative"))
  }

  let byte_count = (length + 7) / 8
  return Err(error.failure("validity bitmap is truncated")) when data.len() < byte_count

  var i = 0
  let out: List[Bool] = collect {
    while i < length {
      let byte = byte_at(data, i / 8)?
      let bit = i % 8
      let mask = pow2(bit)
      yield mod_floor(byte, mask * 2) >= mask
      i = i + 1
    }
  }

  Ok(out)
}

## Number of bytes needed for a validity bitmap of length elements.
export pure validity_byte_count(length: Int) -> Int {
  (length + 7) / 8
}

## UTF-8 byte length of a string (via its encoded form).
export pure utf8_byte_count(text: Str) -> Result[Int, Error] {
  let raw = bytes.from_text(text)?
  Ok(raw.len())
}

## Encode a UTF-8 string as bytes.
export pure utf8_bytes(text: Str) -> Result[Bytes, Error] {
  bytes.from_text(text)
}
