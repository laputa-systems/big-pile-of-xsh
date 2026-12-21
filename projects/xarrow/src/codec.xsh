##! Low-level little-endian integer and IEEE-754 binary64 codecs for xarrow.
use bytes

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
  bytes.pack_signed(value, 4, "little")
}

## Pack a signed 64-bit integer little-endian.
export pure pack_int64_le(value: Int) -> Result[Bytes, Error] {
  bytes.pack_signed(value, 8, "little")
}

## Pack an unsigned 32-bit integer little-endian.
export pure pack_u32_le(value: Int) -> Result[Bytes, Error] {
  bytes.pack_le(value, 4)
}

## Pack an unsigned 16-bit integer little-endian.
export pure pack_u16_le(value: Int) -> Result[Bytes, Error] {
  bytes.pack_le(value, 2)
}

## Pack a signed 16-bit integer little-endian.
export pure pack_i16_le(value: Int) -> Result[Bytes, Error] {
  bytes.pack_signed(value, 2, "little")
}

## Read a little-endian unsigned 32-bit integer at offset.
export pure unpack_u32_le(data: Bytes, offset: Int) -> Result[Int, Error] {
  return Err(error.failure("uint32 read out of range")) when offset < 0 or offset > data.len() - 4
  bytes.unpack_le(data, 4, offset:)
}

## Read a little-endian unsigned 16-bit integer at offset.
export pure unpack_u16_le(data: Bytes, offset: Int) -> Result[Int, Error] {
  return Err(error.failure("uint16 read out of range")) when offset < 0 or offset > data.len() - 2
  bytes.unpack_le(data, 2, offset:)
}

## Read a little-endian signed 32-bit integer at offset.
export pure unpack_int32_le(data: Bytes, offset: Int) -> Result[Int, Error] {
  bytes.unpack_signed(data, offset, 4, "little")
}

## Read a little-endian signed 64-bit integer at offset.
export pure unpack_int64_le(data: Bytes, offset: Int) -> Result[Int, Error] {
  bytes.unpack_signed(data, offset, 8, "little")
}

## Read a little-endian signed 16-bit integer at offset.
export pure unpack_i16_le(data: Bytes, offset: Int) -> Result[Int, Error] {
  bytes.unpack_signed(data, offset, 2, "little")
}

## Convert a Float to its IEEE-754 binary64 bit pattern as a signed Int.
export pure float_to_bits_i64(value: Float) -> Result[Int, Error] {
  unpack_int64_le(pack_float64_le(value)?, 0)
}

## Convert an IEEE-754 binary64 bit pattern (signed Int) back to a Float.
export pure bits_to_float_i64(bits: Int) -> Result[Float, Error] {
  unpack_float64_le(pack_int64_le(bits)?, 0)
}

## Pack a Float as little-endian binary64 bytes.
export pure pack_float64_le(value: Float) -> Result[Bytes, Error] {
  bytes.pack_float(value, "binary64", "little")
}

## Read a little-endian binary64 Float at offset.
export pure unpack_float64_le(data: Bytes, offset: Int) -> Result[Float, Error] {
  bytes.unpack_float(data, offset, "binary64", "little")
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
      yield byte.bit_and(mask) != 0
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
