##! Forward-assembled FlatBuffers builder and reader for Arrow metadata.
## FlatBuffers builder: an append-only byte list with a patch list for forward references.
export type FbPatch = {pos: Int, target: Int}

## The builder state: byte list plus pending offset patches.
export type FbBuilder = {buf: List[Int], patches: List[FbPatch], root_pos: Int}

## A placeholder slot plus its builder.
export type Slot = {builder: FbBuilder, pos: Int}

## Create an empty builder.
export pure fb_new() -> FbBuilder {
  FbBuilder(buf: [], patches: [], root_pos: -1)
}

## Append one byte.
export pure fb_byte(builder: FbBuilder, value: Int) -> FbBuilder {
  var b = builder
  b.buf += [value % 256]
  b
}

## Append a little-endian u16.
export pure fb_u16(builder: FbBuilder, value: Int) -> FbBuilder {
  var b = builder
  b.buf += [value % 256, value / 256 % 256]
  b
}

## Append a little-endian u32.
export pure fb_u32(builder: FbBuilder, value: Int) -> FbBuilder {
  var b = builder
  b.buf += [value % 256, value / 256 % 256, value / 65536 % 256, value / 16777216 % 256]
  b
}

## Append a little-endian i32.
export pure fb_i32(builder: FbBuilder, value: Int) -> FbBuilder {
  fb_u32(builder, (value + 4294967296) % 4294967296)
}

## Append a little-endian i64.
export pure fb_i64(builder: FbBuilder, value: Int) -> FbBuilder {
  var v = value
  var i = 0
  let digits: List[Int] = collect {
    while i < 8 {
      let digit = if v >= 0 { v % 256 } else { (v + 256 * 281474976710656) % 256 }
      yield digit
      v = v / 256
      i = i + 1
    }
  }

  var b = builder
  b.buf += digits
  b
}

## Append padding zeros until the position is a multiple of align.
export pure fb_align(builder: FbBuilder, align: Int) -> FbBuilder {
  var b = builder
  while b.buf.len() % align != 0 {
    b = fb_byte(b, 0)
  }

  b
}

## Append a uoffset placeholder (value 0) and return its slot position.
## Patch it later with fb_patch once the target object exists after the slot.
export pure fb_placeholder(builder: FbBuilder) -> Slot {
  let b = fb_u32(builder, 0)
  {builder: b, pos: b.buf.len() - 4}
}

## Record a patch fixing a placeholder slot to point at target.
export pure fb_patch(builder: FbBuilder, slot: Int, target: Int) -> FbBuilder {
  var b = builder
  b.patches += [FbPatch(pos: slot, target:)]
  b
}

## Reserve the 4-byte root offset at buffer start.
export pure fb_reserve_root(builder: FbBuilder) -> FbBuilder {
  fb_u32(builder, 0)
}

## Patch the soffset at table_pos to point at vtable_pos.
export pure fb_set_soff(builder: FbBuilder, table_pos: Int, vtable_pos: Int) -> FbBuilder {
  var b = builder
  let delta = table_pos - vtable_pos
  let v = (delta + 4294967296) % 4294967296
  b.buf[table_pos] = v % 256
  var v1 = v / 256
  b.buf[table_pos + 1] = v1 % 256
  var v2 = v / 65536
  b.buf[table_pos + 2] = v2 % 256
  b.buf[table_pos + 3] = v / 16777216
  b
}

## Write a vtable at the current position; returns the builder and vtable position.
export pure fb_write_vtable(builder: FbBuilder, object_size: Int, offsets: List[Int]) -> Slot {
  let b = fb_align(builder, 2)
  let pos = b.buf.len()
  var next = fb_u16(b, 4 + offsets.len() * 2)
  next = fb_u16(next, object_size)
  var i = 0
  while i < offsets.len() {
    next = fb_u16(next, offsets[i])
    i = i + 1
  }

  Slot(next, pos)
}

## Append an inline i16 (for union type discriminators).
export pure fb_i16(builder: FbBuilder, value: Int) -> FbBuilder {
  fb_u16(builder, (value + 65536) % 65536)
}

## Read a little-endian u16 at offset.
export pure fb_read_u16(data: Bytes, offset: Int) -> Result[Int, Error] {
  let b0 = data.byte_at(offset)
  let b1 = data.byte_at(offset + 1)
  if b0 == null or b1 == null {
    Err(error.failure("flatbuffer u16 out of range"))
  } else {
    Ok(b0 + b1 * 256)
  }
}

## Read a little-endian u32 at offset.
export pure fb_read_u32(data: Bytes, offset: Int) -> Result[Int, Error] {
  let b0 = data.byte_at(offset)
  let b1 = data.byte_at(offset + 1)
  let b2 = data.byte_at(offset + 2)
  let b3 = data.byte_at(offset + 3)
  if b0 == null or b1 == null or b2 == null or b3 == null {
    Err(error.failure("flatbuffer u32 out of range"))
  } else {
    Ok(b0 + b1 * 256 + b2 * 65536 + b3 * 16777216)
  }
}

## Read a little-endian i32 at offset.
export pure fb_read_i32(data: Bytes, offset: Int) -> Result[Int, Error] {
  let v = fb_read_u32(data, offset)?
  if v >= 2147483648 {
    Ok(v - 4294967296)
  } else {
    Ok(v)
  }
}

## Read a little-endian i64 at offset.
export pure fb_read_i64(data: Bytes, offset: Int) -> Result[Int, Error] {
  var low = 0
  var place = 1
  var i = 0
  while i < 7 {
    let b = data.byte_at(offset + i)
    return Err(error.failure("flatbuffer i64 out of range")) when b == null

    low = low + b * place
    place = place * 256
    i = i + 1
  }

  let top = data.byte_at(offset + 7)
  if top == null {
    Err(error.failure("flatbuffer i64 out of range"))
  } else if top >= 128 {
    Ok(low + (top - 256) * 72057594037927936)
  } else {
    Ok(low + top * 72057594037927936)
  }
}

## Read a little-endian i16 at offset.
export pure fb_read_i16(data: Bytes, offset: Int) -> Result[Int, Error] {
  let v = fb_read_u16(data, offset)?
  if v >= 32768 {
    Ok(v - 65536)
  } else {
    Ok(v)
  }
}

## Read a little-endian byte as a signed value.
export pure fb_read_i8(data: Bytes, offset: Int) -> Result[Int, Error] {
  let b = data.byte_at(offset)
  if b == null {
    Err(error.failure("flatbuffer byte out of range"))
  } else if b >= 128 {
    Ok(b - 256)
  } else {
    Ok(b)
  }
}

## Resolve a uoffset at pos: returns the absolute target position.
## An offset below 4 would point into itself, so it is damage; zero never means absent.
export pure fb_resolve(data: Bytes, pos: Int) -> Result[Int, Error] {
  let delta = fb_read_u32(data, pos)?
  return Err(error.failure("flatbuffer offset points into itself")) when delta < 4

  # Every table, vector and string starts with a 32-bit word.
  return Err(error.failure("flatbuffer offset is not aligned")) when (pos + delta) % 4 != 0

  Ok(pos + delta)
}

## Resolve a soffset at pos: returns the absolute target position.
export pure fb_resolve_soff(data: Bytes, pos: Int) -> Result[Int, Error] {
  let delta = fb_read_i32(data, pos)?
  Ok(pos - delta)
}

## Read the root table position from the buffer start.
export pure fb_root(data: Bytes) -> Result[Int, Error] {
  fb_read_u32(data, 0)
}

pure fb_table_field_with_width(data: Bytes, table_pos: Int, field_id: Int, field_width: Int) -> Result[Int?, Error] {
  let vtable_pos = fb_resolve_soff(data, table_pos)?
  if vtable_pos < 0 or vtable_pos + 4 > data.len() {
    return Err(error.failure("flatbuffer vtable out of range"))
  }

  let vtable_size = fb_read_u16(data, vtable_pos)?
  let object_size = fb_read_u16(data, vtable_pos + 2)?
  if vtable_size < 4 or vtable_size % 2 != 0 or vtable_pos + vtable_size > data.len() {
    return Err(error.failure("invalid flatbuffer vtable size"))
  }

  if table_pos % 4 != 0 or vtable_pos % 2 != 0 {
    return Err(error.failure("flatbuffer table is not aligned"))
  }

  if object_size < 4 or table_pos < 0 or table_pos + object_size > data.len() {
    return Err(error.failure("flatbuffer table out of range"))
  }

  return Ok(null) when vtable_size < 4 + field_id * 2 + 2

  let offset = fb_read_u16(data, vtable_pos + 4 + field_id * 2)?
  return Ok(null) when offset == 0
  if offset < 4 or offset + field_width > object_size {
    return Err(error.failure("flatbuffer field offset out of table"))
  }

  let slot = table_pos + offset
  return Err(error.failure("flatbuffer field is not aligned")) when slot % field_width != 0
  Ok(slot)
}

## Read a table field: returns Ok(null) when absent, Ok(some slot) when present.
export pure fb_table_field(data: Bytes, table_pos: Int, field_id: Int) -> Result[Int?, Error] {
  fb_table_field_with_width(data, table_pos, field_id, 1)
}

## Read a uoffset field: returns Ok(null) when absent, else the target position.
export pure fb_uoffset_field(data: Bytes, table_pos: Int, field_id: Int) -> Result[Int?, Error] {
  let slot = fb_table_field_with_width(data, table_pos, field_id, 4)?
  if slot == null {
    Ok(null)
  } else {
    let pos = slot
    fb_resolve(data, pos)
  }
}

## Read a string field. The format requires a zero byte after the text.
export pure fb_string_field(data: Bytes, table_pos: Int, field_id: Int) -> Result[Str?, Error] {
  let target = fb_uoffset_field(data, table_pos, field_id)?
  if target == null {
    Ok(null)
  } else {
    let pos = target
    let length = fb_read_u32(data, pos)?
    let start = pos + 4
    let end = start + length
    return Err(error.failure("flatbuffer string overruns buffer")) when end >= data.len()
    return Err(error.failure("flatbuffer string has no zero byte after it")) when data.byte_at(end) != 0

    let raw = data[start..end]
    Ok(raw as Str)
  }
}

## Read a bool field with default false.
export pure fb_bool_field(data: Bytes, table_pos: Int, field_id: Int) -> Result[Bool, Error] {
  let slot = fb_table_field_with_width(data, table_pos, field_id, 1)?
  if slot == null {
    Ok(false)
  } else {
    let b = data.byte_at(slot)
    Ok(b != null and b != 0)
  }
}

## Read an i32 field with default 0.
export pure fb_i32_field(data: Bytes, table_pos: Int, field_id: Int) -> Result[Int, Error] {
  let slot = fb_table_field_with_width(data, table_pos, field_id, 4)?
  if slot == null {
    Ok(0)
  } else {
    fb_read_i32(data, slot)
  }
}

## Read an i64 field with default 0.
export pure fb_i64_field(data: Bytes, table_pos: Int, field_id: Int) -> Result[Int, Error] {
  let slot = fb_table_field_with_width(data, table_pos, field_id, 8)?
  if slot == null {
    Ok(0)
  } else {
    fb_read_i64(data, slot)
  }
}

## Read an i16 field with default 0.
export pure fb_i16_field(data: Bytes, table_pos: Int, field_id: Int) -> Result[Int, Error] {
  let slot = fb_table_field_with_width(data, table_pos, field_id, 2)?
  if slot == null {
    Ok(0)
  } else {
    fb_read_i16(data, slot)
  }
}

## Read a vector length at a resolved vector position.
export pure fb_vector_len(data: Bytes, vector_pos: Int) -> Result[Int, Error] {
  fb_read_u32(data, vector_pos)
}

## Element position within a vector of fixed-width elements.
export pure fb_vector_elem(vector_pos: Int, index: Int, elem_size: Int) -> Int {
  vector_pos + 4 + index * elem_size
}

## Finish a builder: resolve all offset patches and emit Bytes.
export pure fb_finish(builder: FbBuilder) -> Result[Bytes, Error] {
  var buf = builder.buf
  var i = 0
  while i < builder.patches.len() {
    let patch = builder.patches[i]
    let delta = patch.target - patch.pos
    if delta <= 0 or delta > 4294967295 {
      return Err(error.failure("flatbuffer offset patch invalid"))
    }

    buf[patch.pos] = delta % 256
    var d1 = delta / 256
    buf[patch.pos + 1] = d1 % 256
    var d2 = delta / 65536
    buf[patch.pos + 2] = d2 % 256
    buf[patch.pos + 3] = delta / 16777216
    i = i + 1
  }

  bytes.from_ints(buf)
}

## Read a one-byte union discriminator.
export pure fb_u8_field(data: Bytes, table_pos: Int, field_id: Int) -> Result[Int, Error] {
  let slot = fb_table_field_with_width(data, table_pos, field_id, 1)?
  if slot == null {
    Ok(0)
  } else if let value = data.byte_at(slot) {
    Ok(value)
  } else {
    Err(error.failure("truncated union discriminator"))
  }
}
