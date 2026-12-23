##! Low-level little-endian integer and IEEE-754 binary64 codecs for xarrow.
use bytes

const FLOAT32_INFINITY = b"\0\0\x80\x7f"

const FLOAT32_NEGATIVE_INFINITY = b"\0\0\x80\xff"

const BIT_MASKS = [1, 2, 4, 8, 16, 32, 64, 128]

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

## Pack a Float as little-endian binary32 bytes, rounding to the nearest value.
## A finite value that binary32 cannot hold is an error, not infinity.
export pure pack_float32_le(value: Float) -> Result[Bytes, Error] {
  let packed = bytes.pack_float(value, "binary32", "little")?
  let infinity = 1.0 / 0.0
  if value > -infinity and value < infinity and packed in [FLOAT32_INFINITY, FLOAT32_NEGATIVE_INFINITY] {
    return Err(error.failure("value does not fit float32"))
  }

  Ok(packed)
}

## Pack integers of 1, 2, 4 or 8 bytes little-endian, a null as zero.
export pure pack_integers(values: List[Int?], width: Int, signed: Bool) -> Result[Bytes, Error] {
  guard width > 2 else {
    let count = if width == 1 { 256 } else { 65536 }
    let low = if signed { -(count / 2) } else { 0 }
    let digits: List[Int] = collect {
      for v in values {
        let value = v ?? 0
        return Err(error.failure("integer does not fit its column")) when value < low or value >= low + count
        let word = if value < 0 { value + count } else { value }
        yield word % 256
        yield word / 256 when width == 2
      }
    }

    return bytes.from_ints(digits)
  }

  let parts: List[Bytes] = collect {
    if signed {
      for v in values { yield bytes.pack_signed(v ?? 0, width, "little")? }
    } else {
      for v in values { yield bytes.pack_le(v ?? 0, width)? }
    }
  }

  Ok(bytes.concat(parts))
}

## Read a little-endian binary64 Float at offset.
export pure unpack_float64_le(data: Bytes, offset: Int) -> Result[Float, Error] {
  bytes.unpack_float(data, offset, "binary64", "little")
}

## Encode a validity bitmap: bit i is 1 when valid[i] is true.
export pure encode_validity_bitmap(valid: List[Bool]) -> Result[Bytes, Error] {
  var byte = 0
  var mask = 1
  let out: List[Int] = collect {
    for flag in valid {
      if flag {
        byte += mask
      }

      mask *= 2
      if mask == 256 {
        yield byte
        byte = 0
        mask = 1
      }
    }

    yield byte when mask > 1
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

  let flags = [
    byte.bit_and(mask) != 0
    for byte in data[..byte_count]
    for mask in BIT_MASKS
  ]
  Ok(flags[..length])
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
