##! Arrow IPC stream writer and reader.
use src.codec as xcodec
use src.fb as fbmod
use src.types

## The metadata version written by this implementation (V5).
export const METADATA_VERSION = 4

# Schema.fbs TimeUnit in enum order.
const TIME_UNITS = [types.Second, types.Millisecond, types.Microsecond, types.Nanosecond]

## One Buffer metadata entry.
export type BufferMeta = {offset: Int, length: Int}

## One FieldNode metadata entry.
export type FieldNodeMeta = {length: Int, null_count: Int}

## A column split into Arrow buffers: validity, then value buffers (Utf8: offsets, data).
export type ColumnBuffers = {validity: Bytes, values: List[Bytes]}

## The assembled body plus buffer metadata.
export type BodyAssembly = {body: Bytes, metas: List[BufferMeta]}

## A field shell with name and type slots.
export type FieldShell = {builder: fbmod.FbBuilder, pos: Int, name_slot: Int, type_slot: Int, children_slot: Int}

pure build_string_at(builder: fbmod.FbBuilder, slot: Int, text: Str) -> Result[fbmod.FbBuilder, Error] {
  let raw = bytes.from_text(text)?
  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_u32(b, raw.len())
  var i = 0
  while i < raw.len() {
    b = fbmod.fb_byte(b, raw.byte_at(i) ?? 0)
    i = i + 1
  }

  b = fbmod.fb_byte(b, 0)
  Ok(fbmod.fb_patch(b, slot, pos))
}

pure build_int_type_at(
  builder: fbmod.FbBuilder,
  slot: Int,
  bit_width: Int,
  signed: Bool,
) -> Result[fbmod.FbBuilder, Error] {
  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_i32(b, -8)
  b = fbmod.fb_i32(b, bit_width)
  b = fbmod.fb_align(fbmod.fb_byte(b, if signed { 1 } else { 0 }), 4)
  let vt = fbmod.fb_write_vtable(b, 12, [4, 8])
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  fbmod.fb_patch(b, slot, pos)
}

# A type table whose only field is an int16 enum: FloatingPoint.precision, Date.unit,
# Duration.unit or the unit of a Timestamp without a zone.
pure build_enum_type_at(builder: fbmod.FbBuilder, slot: Int, value: Int) -> Result[fbmod.FbBuilder, Error] {
  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_i32(b, -6)
  b = fbmod.fb_i16(b, value)
  let vt = fbmod.fb_write_vtable(b, 6, [4])
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  fbmod.fb_patch(b, slot, pos)
}

# A Time table: the unit and the bit width that goes with it.
pure build_time_type_at(
  builder: fbmod.FbBuilder,
  slot: Int,
  unit: types.TimeUnit,
  bit_width: Int,
) -> Result[fbmod.FbBuilder, Error] {
  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_i32(b, 0)
  b = fbmod.fb_align(fbmod.fb_i16(b, unit_code(unit)), 4)
  b = fbmod.fb_i32(b, bit_width)
  let vt = fbmod.fb_write_vtable(b, 12, [4, 8])
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  fbmod.fb_patch(b, slot, pos)
}

# A type table whose only field is an int32: FixedSizeBinary.byteWidth.
pure build_width_type_at(builder: fbmod.FbBuilder, slot: Int, width: Int) -> Result[fbmod.FbBuilder, Error] {
  return Err(error.failure("fixed-size binary width is out of range")) when width > 2147483647

  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_i32(fbmod.fb_i32(b, 0), width)
  let vt = fbmod.fb_write_vtable(b, 8, [4])
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  fbmod.fb_patch(b, slot, pos)
}

pure unit_code(unit: types.TimeUnit) -> Int {
  match unit {
    types.Second => 0
    types.Millisecond => 1
    types.Microsecond => 2
    types.Nanosecond => 3
  }
}

pure build_timestamp_type_at(
  builder: fbmod.FbBuilder,
  slot: Int,
  unit: types.TimeUnit,
  zone: Str?,
) -> Result[fbmod.FbBuilder, Error] {
  let code = unit_code(unit)
  return build_enum_type_at(builder, slot, code) when zone == null
  return Err(error.failure("timestamp zone is empty; use null")) when zone == ""

  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_i32(b, 0)
  b = fbmod.fb_align(fbmod.fb_i16(b, code), 4)
  let zone_slot = fbmod.fb_placeholder(b)
  let vt = fbmod.fb_write_vtable(zone_slot.builder, 12, [4, 8])
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  build_string_at(fbmod.fb_patch(b, slot, pos), zone_slot.pos, zone)
}

pure build_empty_type_at(builder: fbmod.FbBuilder, slot: Int) -> Result[fbmod.FbBuilder, Error] {
  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  let vt = fbmod.fb_write_vtable(fbmod.fb_i32(b, 0), 4, [])
  fbmod.fb_patch(fbmod.fb_set_soff(vt.builder, pos, vt.pos), slot, pos)
}

# The Type union member that names a kind in Schema.fbs.
pure type_code(kind: types.TypeId) -> Int {
  match kind {
    types.Int8 | .Int16 | .Int32 | .Int64 => 2
    types.UInt8 | .UInt16 | .UInt32 | .UInt64 => 2
    types.Float32 | .Float64 => 3
    types.Binary => 4
    types.Utf8 | .DictUtf8(_) => 5
    types.BoolT => 6
    types.Date32 | .Date64 => 8
    types.Time32(_) | .Time64(_) => 9
    types.Timestamp(_, _) => 10
    types.ListOf(_) => 12
    types.StructOf(_) => 13
    types.FixedBinary(_) => 15
    types.DurationOf(_) => 18
  }
}

pure build_type_at(builder: fbmod.FbBuilder, slot: Int, kind: types.TypeId) -> Result[fbmod.FbBuilder, Error] {
  match kind {
    types.Int8 => build_int_type_at(builder, slot, 8, true)
    types.Int16 => build_int_type_at(builder, slot, 16, true)
    types.Int32 => build_int_type_at(builder, slot, 32, true)
    types.Int64 => build_int_type_at(builder, slot, 64, true)
    types.UInt8 => build_int_type_at(builder, slot, 8, false)
    types.UInt16 => build_int_type_at(builder, slot, 16, false)
    types.UInt32 => build_int_type_at(builder, slot, 32, false)
    types.UInt64 => build_int_type_at(builder, slot, 64, false)
    types.Float32 => build_enum_type_at(builder, slot, 1)
    types.Float64 => build_enum_type_at(builder, slot, 2)
    types.Date32 => build_enum_type_at(builder, slot, 0)
    types.Date64 => build_enum_type_at(builder, slot, 1)
    types.Time32(unit) => build_time_type_at(builder, slot, unit, 32)
    types.Time64(unit) => build_time_type_at(builder, slot, unit, 64)
    types.Timestamp(unit, zone) => build_timestamp_type_at(builder, slot, unit, zone)
    types.DurationOf(unit) => build_enum_type_at(builder, slot, unit_code(unit))
    types.FixedBinary(width) => build_width_type_at(builder, slot, width)
    types.BoolT | .Utf8 | .Binary => build_empty_type_at(builder, slot)
    types.ListOf(_) | .StructOf(_) => build_empty_type_at(builder, slot)
    types.DictUtf8(_) => Err(error.failure("writing dictionary-encoded columns is unsupported"))
  }
}

# The fields inside a list or struct.
pure child_fields(kind: types.TypeId) -> List[types.Field] {
  match kind {
    types.ListOf(item) => [item]
    types.StructOf(fields) => fields
    else => []
  }
}

pure build_field_shell(
  builder: fbmod.FbBuilder,
  nullable: Bool,
  type_id: Int,
  nested: Bool,
) -> Result[FieldShell, Error] {
  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_i32(b, -12)
  let name_slot_result = fbmod.fb_placeholder(b)
  b = name_slot_result.builder
  let name_slot = name_slot_result.pos
  b = fbmod.fb_byte(b, if nullable { 1 } else { 0 })
  b = fbmod.fb_byte(b, 0)
  b = fbmod.fb_i16(b, type_id)
  let type_slot_result = fbmod.fb_placeholder(b)
  b = type_slot_result.builder
  let type_slot = type_slot_result.pos
  let children_slot = b.buf.len()
  if nested { b = fbmod.fb_u32(b, 0) }

  # The fifth entry is the dictionary, which is never written.
  let vt = if nested {
    fbmod.fb_write_vtable(b, 20, [4, 8, 10, 12, 0, 16])
  } else {
    fbmod.fb_write_vtable(b, 16, [4, 8, 10, 12])
  }
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  Ok(FieldShell(builder: b, pos:, name_slot:, type_slot:, children_slot:))
}

# Write a vector of fields at the current position and point SLOT at it.
pure build_fields_at(builder: fbmod.FbBuilder, slot: Int, fields: List[types.Field]) -> Result[fbmod.FbBuilder, Error] {
  var b = fbmod.fb_align(builder, 4)
  let vector_pos = b.buf.len()
  b = fbmod.fb_u32(b, fields.len())
  for _ in fields { b = fbmod.fb_u32(b, 0) }
  b = fbmod.fb_patch(b, slot, vector_pos)
  var i = 0
  while i < fields.len() {
    let field = fields[i]
    let children = child_fields(field.kind)
    let shell = build_field_shell(b, field.nullable, type_code(field.kind), ! children.is_empty())?
    b = build_string_at(shell.builder, shell.name_slot, field.name)?
    b = build_type_at(b, shell.type_slot, field.kind)?
    b = fbmod.fb_patch(b, vector_pos + 4 + i * 4, shell.pos)
    if ! children.is_empty() { b = build_fields_at(b, shell.children_slot, children)? }
    i = i + 1
  }

  Ok(b)
}

## Write a Schema table at the current position and point SLOT at it.
export pure build_schema_at(
  builder: fbmod.FbBuilder,
  slot: Int,
  fields: List[types.Field],
) -> Result[fbmod.FbBuilder, Error] {
  for field in fields { types.validate_kind(field.kind) }

  var b = fbmod.fb_align(builder, 4)
  let schema_pos = b.buf.len()
  let fields_slot = fbmod.fb_placeholder(fbmod.fb_i32(b, -4))
  let schema_vt = fbmod.fb_write_vtable(fields_slot.builder, 8, [0, 4])
  b = fbmod.fb_set_soff(schema_vt.builder, schema_pos, schema_vt.pos)
  build_fields_at(fbmod.fb_patch(b, slot, schema_pos), fields_slot.pos, fields)
}

## Write an IPC stream message: continuation, metadata length, padded metadata, body.
export pure write_ipc_message(metadata: Bytes, body: Bytes) -> Result[Bytes, Error] {
  let meta_len = metadata.len()
  let padded_meta_len = (meta_len + 7) / 8 * 8
  var parts = []
  parts += [xcodec.pack_u32_le(4294967295)?]
  parts += [xcodec.pack_u32_le(padded_meta_len)?]
  parts += [metadata]
  let pad = padded_meta_len - meta_len
  if pad > 0 {
    parts += [bytes.from_ints(repeat_int(0, pad))?]
  }

  parts += [body]
  Ok(bytes.concat(parts))
}

## Build a Schema FlatBuffer for the given fields (parent-first assembly).
export pure build_schema_flatbuffer(fields: List[types.Field]) -> Result[Bytes, Error] {
  var builder = fbmod.fb_reserve_root(fbmod.fb_new())
  var b = fbmod.fb_align(builder, 8)
  let msg_table_pos = b.buf.len()
  b = fbmod.fb_i32(b, -20)
  b = fbmod.fb_i16(b, METADATA_VERSION)
  b = fbmod.fb_i16(b, 1)
  let header_slot_result = fbmod.fb_placeholder(b)
  b = header_slot_result.builder
  let header_slot = header_slot_result.pos
  b = fbmod.fb_i64(fbmod.fb_align(b, 8), 0)
  let msg_vt = fbmod.fb_write_vtable(b, 24, [4, 6, 8, 16])
  b = fbmod.fb_set_soff(msg_vt.builder, msg_table_pos, msg_vt.pos)
  b = build_schema_at(b, header_slot, fields)?
  let patched = fbmod.fb_patch(b, 0, msg_table_pos)
  fbmod.fb_finish(patched)
}

## Write a schema message with no body.
export pure write_schema_message(fields: List[types.Field]) -> Result[Bytes, Error] {
  let metadata = build_schema_flatbuffer(fields)?
  write_ipc_message(metadata, bytes.from_ints([])?)
}

pure repeat_int(value: Int, count: Int) -> List[Int] {
  var i = 0
  let out: List[Int] = collect {
    while i < count {
      yield value
      i = i + 1
    }
  }

  out
}

# The Arrow offsets of a run of values, each null or LENGTHS bytes long.
pure pack_offsets(lengths: List[Int]) -> Result[Bytes, Error] {
  var total = 0
  let parts: List[Bytes] = collect {
    yield xcodec.pack_int32_le(0)?
    for length in lengths {
      total += length
      yield xcodec.pack_int32_le(total)?
    }
  }

  Ok(bytes.concat(parts))
}

pure integer_buffers(values: List[Int?], width: Int, signed: Bool) -> Result[ColumnBuffers, Error] {
  let validity = xcodec.encode_validity_bitmap([v != null for v in values])?
  Ok(ColumnBuffers(validity, [xcodec.pack_integers(values, width, signed)?]))
}

## Split a column into Arrow buffers. For a list or struct this leaves out the children.
export pure split_column(col: types.Column) -> Result[ColumnBuffers, Error] {
  match col {
    types.I8Col(values) => integer_buffers(values, 1, true)
    types.I16Col(values) => integer_buffers(values, 2, true)
    types.U8Col(values) => integer_buffers(values, 1, false)
    types.U16Col(values) => integer_buffers(values, 2, false)
    types.U32Col(values) => integer_buffers(values, 4, false)
    types.I32Col(values) | .Date32Col(values) => integer_buffers(values, 4, true)
    types.I64Col(values) | .TimestampCol(values) | .DurationCol(values) => integer_buffers(values, 8, true)
    types.U64Col(values) | .Date64Col(values) => integer_buffers(values, 8, true)
    types.TimeCol(_) => Err(error.failure("a time column needs its field to be written"))
    types.F64Col(values) => {
      let validity = xcodec.encode_validity_bitmap([v != null for v in values])?
      let parts: List[Bytes] = collect {
        for v in values {
          yield xcodec.pack_float64_le(if v == null { 0.0 } else { v })?
        }
      }

      Ok(ColumnBuffers(validity, [bytes.concat(parts)]))
    }
    types.F32Col(values) => {
      let validity = xcodec.encode_validity_bitmap([v != null for v in values])?
      let parts: List[Bytes] = collect {
        for v in values {
          yield xcodec.pack_float32_le(if v == null { 0.0 } else { v })?
        }
      }

      Ok(ColumnBuffers(validity, [bytes.concat(parts)]))
    }
    types.BoolCol(values) => {
      let validity = xcodec.encode_validity_bitmap([v != null for v in values])?
      let packed = xcodec.encode_validity_bitmap([v ?? false for v in values])?
      Ok(ColumnBuffers(validity, [packed]))
    }
    types.Utf8Col(values) => {
      let validity = xcodec.encode_validity_bitmap([v != null for v in values])?
      let parts: List[Bytes] = collect {
        for v in values {
          if v == null { yield b"" } else { yield bytes.from_text(v) }
        }
      }

      Ok(ColumnBuffers(validity, [pack_offsets([part.len() for part in parts])?, bytes.concat(parts)]))
    }
    types.BinaryCol(values) => {
      let validity = xcodec.encode_validity_bitmap([v != null for v in values])?
      let parts = [v ?? b"" for v in values]
      Ok(ColumnBuffers(validity, [pack_offsets([part.len() for part in parts])?, bytes.concat(parts)]))
    }
    types.ListCol(data) => {
      let validity = xcodec.encode_validity_bitmap(data.valid)?
      let first = data.offsets[0]
      let offsets: List[Int?] = [offset - first for offset in data.offsets]
      Ok(ColumnBuffers(validity, [xcodec.pack_integers(offsets, 4, true)?]))
    }
    types.StructCol(data) => Ok(ColumnBuffers(xcodec.encode_validity_bitmap(data.valid)?, []))
    types.DictCol(_) => Err(error.failure("writing dictionary-encoded columns is unsupported"))
  }
}

# The buffers of a column whose layout depends on its field and not only on its values.
pure split_field_column(col: types.Column, kind: types.TypeId) -> Result[ColumnBuffers, Error] {
  match kind {
    types.Time32(_) => integer_buffers(types.integer_values(col) ?? [], 4, true)
    types.Time64(_) => integer_buffers(types.integer_values(col) ?? [], 8, true)
    types.FixedBinary(width) => {
      let values = if let .BinaryCol(raw) = col { raw } else { [] }
      let blank = bytes.zero(width)?
      let validity = xcodec.encode_validity_bitmap([v != null for v in values])?
      Ok(ColumnBuffers(validity, [bytes.concat([v ?? blank for v in values])]))
    }
    else => split_column(col)
  }
}

# The columns inside a list or struct. A list keeps only the values its offsets span.
pure child_columns(col: types.Column) -> Result[List[types.Column], Error] {
  match col {
    types.ListCol(data) => {
      let first = data.offsets[0]
      let last = data.offsets[-1]
      Ok([types.slice_column(data.values, first, last - first)?])
    }
    types.StructCol(data) => Ok(data.children)
    else => Ok([])
  }
}

# Every buffer of a column in the order of Arrow's record batch: the column, then its children.
pure column_buffers(col: types.Column, kind: types.TypeId) -> Result[List[Bytes], Error] {
  let split = split_field_column(col, kind)?
  var out = [split.validity, @split.values]
  let fields = child_fields(kind)
  let children = child_columns(col)?
  for i in range(fields.len()) { out += column_buffers(children[i], fields[i].kind)? }
  Ok(out)
}

# The nodes of a column in the same order.
pure column_nodes(col: types.Column) -> Result[List[FieldNodeMeta], Error] {
  var out = [FieldNodeMeta(length: types.column_length(col), null_count: types.column_null_count(col))]
  for child in child_columns(col)? { out += column_nodes(child)? }
  Ok(out)
}

## Assemble the record-batch body: buffers in order, each padded to an 8-byte boundary.
export pure build_body(batch: types.RecordBatch) -> Result[BodyAssembly, Error] {
  var chunks = []
  var metas: List[BufferMeta] = []
  var cursor = 0
  for index in range(batch.columns.len()) {
    for buf in column_buffers(batch.columns[index], batch.fields[index].kind)? {
      metas += [BufferMeta(offset: cursor, length: buf.len())]
      chunks += [buf]
      let padded = (buf.len() + 7) / 8 * 8
      if padded > buf.len() {
        chunks += [bytes.from_ints(repeat_int(0, padded - buf.len()))?]
      }

      cursor = cursor + padded
    }
  }

  Ok(BodyAssembly(bytes.concat(chunks), metas))
}

## Build a RecordBatch FlatBuffer (parent-first assembly) for the given body metadata.
export pure build_record_batch_flatbuffer(
  batch: types.RecordBatch,
  body_length: Int,
  metas: List[BufferMeta],
) -> Result[Bytes, Error] {
  var builder = fbmod.fb_reserve_root(fbmod.fb_new())
  var b = fbmod.fb_align(builder, 8)
  let msg_table_pos = b.buf.len()
  b = fbmod.fb_i32(b, -20)
  b = fbmod.fb_i16(b, METADATA_VERSION)
  b = fbmod.fb_i16(b, 3)
  let header_slot_result = fbmod.fb_placeholder(b)
  b = header_slot_result.builder
  let header_slot = header_slot_result.pos
  b = fbmod.fb_i64(fbmod.fb_align(b, 8), body_length)
  let msg_vt = fbmod.fb_write_vtable(b, 24, [4, 6, 8, 16])
  b = fbmod.fb_set_soff(msg_vt.builder, msg_table_pos, msg_vt.pos)
  let rb_pos = b.buf.len()
  b = fbmod.fb_i32(b, -24)
  b = fbmod.fb_i64(b, batch.length)
  let nodes_slot_result = fbmod.fb_placeholder(b)
  b = nodes_slot_result.builder
  let nodes_slot = nodes_slot_result.pos
  let buffers_slot_result = fbmod.fb_placeholder(b)
  b = buffers_slot_result.builder
  let buffers_slot = buffers_slot_result.pos
  let rb_vt = fbmod.fb_write_vtable(b, 20, [4, 12, 16])
  b = fbmod.fb_set_soff(rb_vt.builder, rb_pos, rb_vt.pos)
  b = fbmod.fb_patch(b, header_slot, rb_pos)
  let nodes: List[FieldNodeMeta] = collect {
    for col in batch.columns { yield @column_nodes(col)? }
  }
  b = fbmod.fb_u32(fbmod.fb_align(b, 8), 0)
  let nodes_vec_pos = b.buf.len()
  b = fbmod.fb_u32(b, nodes.len())
  var i = 0
  while i < nodes.len() {
    b = fbmod.fb_i64(b, nodes[i].length)
    b = fbmod.fb_i64(b, nodes[i].null_count)
    i = i + 1
  }

  b = fbmod.fb_patch(b, nodes_slot, nodes_vec_pos)
  b = fbmod.fb_u32(b, 0)
  let buffers_vec_pos = b.buf.len()
  b = fbmod.fb_u32(b, metas.len())
  var j = 0
  while j < metas.len() {
    b = fbmod.fb_i64(b, metas[j].offset)
    b = fbmod.fb_i64(b, metas[j].length)
    j = j + 1
  }

  b = fbmod.fb_patch(b, buffers_slot, buffers_vec_pos)
  let patched = fbmod.fb_patch(b, 0, msg_table_pos)
  fbmod.fb_finish(patched)
}

## Write one record batch as an IPC message.
export pure write_record_batch_message(batch: types.RecordBatch) -> Result[Bytes, Error] {
  types.validate_batch(batch)
  let assembled = build_body(batch)?
  let metadata = build_record_batch_flatbuffer(batch, assembled.body.len(), assembled.metas)?
  write_ipc_message(metadata, assembled.body)
}

## Write a full IPC stream: schema message followed by one message per batch.
export pure write_stream(fields: List[types.Field], batches: List[types.RecordBatch]) -> Result[Bytes, Error] {
  let parts: List[Bytes] = collect {
    yield write_schema_message(fields)?
    for batch in batches {
      return Err(error.failure("batch fields do not match the stream schema")) when batch.fields != fields

      yield write_record_batch_message(batch)?
    }
  }

  Ok(bytes.concat(parts))
}

# How much a text counts against the size of its schema, where a field counts 1.
pure text_cost(text: Str) -> Int {
  text.byte_len() / 128
}

## Check a custom metadata field. Its keys and values are dropped, but a damaged one is an error.
## Returns how much it counts against the size of the schema: entries can share their text.
export pure check_custom_metadata(data: Bytes, table: Int, field_id: Int) -> Result[Int, Error] {
  let vector = fbmod.fb_uoffset_field(data, table, field_id)?
  return Ok(0) when vector == null

  var cost = 0
  for i in range(fbmod.fb_vector_len(data, vector)?) {
    return Err(error.failure("custom metadata is longer than its size allows")) when cost > data.len() / 8

    let entry = fbmod.fb_resolve(data, fbmod.fb_vector_elem(vector, i, 4))?
    let key = fbmod.fb_string_field(data, entry, 0)?
    let value = fbmod.fb_string_field(data, entry, 1)?
    return Err(error.failure("custom metadata entry has no key or no value")) when key == null or value == null
    cost += 1 + text_cost(key) + text_cost(value)
  }

  Ok(cost)
}

# Check what every message starts with and return the position of its root table.
pure decode_message_root(data: Bytes) -> Result[Int, Error] {
  let root = fbmod.fb_root(data)?
  let version = fbmod.fb_i16_field(data, root, 0)?
  return Err(error.failure("unsupported metadata version")) when version != METADATA_VERSION
  let _ = check_custom_metadata(data, root, 4)?
  Ok(root)
}

# An enum or integer field of a type table, with the default that Schema.fbs gives it.
pure enum_field(data: Bytes, table: Int, field_id: Int, absent: Int) -> Result[Int, Error] {
  return Ok(absent) when fbmod.fb_table_field(data, table, field_id)? == null
  fbmod.fb_i16_field(data, table, field_id)
}

pure decode_int_type(data: Bytes, table: Int) -> Result[types.TypeId, Error] {
  let signed = fbmod.fb_bool_field(data, table, 1)?
  match fbmod.fb_i32_field(data, table, 0)? {
    8 => Ok(if signed { types.Int8 } else { types.UInt8 })
    16 => Ok(if signed { types.Int16 } else { types.UInt16 })
    32 => Ok(if signed { types.Int32 } else { types.UInt32 })
    64 => Ok(if signed { types.Int64 } else { types.UInt64 })
    else => Err(error.failure("unsupported integer bit width"))
  }
}

# Read the type of a field that has no children. Every parameter this library cannot represent
# is an error, because reading the values under another type would return wrong numbers
# without a warning.
pure decode_flat_type(data: Bytes, type_id: Int, table: Int) -> Result[types.TypeId, Error] {
  match type_id {
    2 => decode_int_type(data, table)
    3 => {
      let precision = fbmod.fb_i16_field(data, table, 0)?
      return Ok(types.Float32) when precision == 1
      return Ok(types.Float64) when precision == 2
      Err(error.failure("unsupported floating-point precision"))
    }
    4 => Ok(types.Binary)
    5 => Ok(types.Utf8)
    6 => Ok(types.BoolT)
    8 => {
      let unit = enum_field(data, table, 0, 1)?
      return Ok(types.Date32) when unit == 0
      return Ok(types.Date64) when unit == 1
      Err(error.failure("invalid date unit"))
    }
    9 => {
      let code = enum_field(data, table, 0, 1)?
      return Err(error.failure("invalid time unit")) when code < 0 or code >= TIME_UNITS.len()

      let width = if fbmod.fb_table_field(data, table, 1)? == null { 32 } else { fbmod.fb_i32_field(data, table, 1)? }
      return Ok(.Time32(TIME_UNITS[code])) when width == 32 and code < 2
      return Ok(.Time64(TIME_UNITS[code])) when width == 64 and code >= 2
      Err(error.failure("time unit does not fit its bit width"))
    }
    10 => {
      let code = fbmod.fb_i16_field(data, table, 0)?
      return Err(error.failure("invalid timestamp unit")) when code < 0 or code >= TIME_UNITS.len()

      let zone = fbmod.fb_string_field(data, table, 1)?
      Ok(.Timestamp(TIME_UNITS[code], if zone == "" { null } else { zone }))
    }
    15 => {
      let width = fbmod.fb_i32_field(data, table, 0)?
      return Err(error.failure("fixed-size binary width must be at least 1")) when width < 1
      Ok(.FixedBinary(width))
    }
    18 => {
      let code = enum_field(data, table, 0, 1)?
      return Err(error.failure("invalid duration unit")) when code < 0 or code >= TIME_UNITS.len()
      Ok(.DurationOf(TIME_UNITS[code]))
    }
    else => Err(error.failure("unsupported type id in schema"))
  }
}

# Read how a field refers to its dictionary. Only strings have one here.
pure decode_dictionary_type(data: Bytes, encoding: Int, value: types.TypeId) -> Result[types.TypeId, Error] {
  return Err(error.failure("only utf8 dictionaries are supported")) when value != .Utf8
  return Err(error.failure("unsupported dictionary kind")) when fbmod.fb_i16_field(data, encoding, 3)? != 0

  let index_table = fbmod.fb_uoffset_field(data, encoding, 1)?
  let index = if index_table == null { types.Int32 } else { decode_int_type(data, index_table)? }
  let id = fbmod.fb_i64_field(data, encoding, 0)?
  Ok(.DictUtf8(types.DictEncoding(id:, index:, ordered: fbmod.fb_bool_field(data, encoding, 2)?)))
}

type DecodedField = {field: types.Field, count: Int}

type DecodedFields = {fields: List[types.Field], count: Int}

# Read one field and those inside it. BUDGET bounds how many fields the schema may still
# hold, and COUNT is what this one used: offsets can share a table or a text, so a small buffer
# could describe endlessly many. Texts and custom metadata count too, one for each 128 bytes
# or entry, which is less than what they take when they are not shared.
pure decode_field(data: Bytes, field_pos: Int, depth: Int, budget: Int) -> Result[DecodedField, Error] {
  return Err(error.failure("fields are nested too deeply")) when depth >= types.MAX_DEPTH
  return Err(error.failure("schema has more fields or text than its size allows")) when budget < 1

  let name = fbmod.fb_string_field(data, field_pos, 0)? ?? ""
  let nullable = fbmod.fb_bool_field(data, field_pos, 1)?
  let own = 1 + text_cost(name) + check_custom_metadata(data, field_pos, 6)?
  let encoding = fbmod.fb_uoffset_field(data, field_pos, 4)?
  let vector = fbmod.fb_uoffset_field(data, field_pos, 5)?
  let child_count = if vector == null { 0 } else { fbmod.fb_vector_len(data, vector)? }
  let type_id = fbmod.fb_u8_field(data, field_pos, 2)?
  let table = fbmod.fb_uoffset_field(data, field_pos, 3)?
  return Err(error.failure("field type table is missing")) when table == null

  # Some type tables hold nothing to read, so check here that this one is a table.
  let _ = fbmod.fb_table_field(data, table, 0)?
  if type_id == 12 or type_id == 13 {
    return Err(error.failure("only utf8 dictionaries are supported")) when encoding != null
    return Err(error.failure("list field needs exactly one child field")) when type_id == 12 and child_count != 1
    return Err(error.failure("struct without fields is unsupported")) when child_count == 0

    let children = decode_fields(data, vector ?? 0, depth + 1, budget - own)?
    let kind: types.TypeId = if type_id == 12 { .ListOf(children.fields[0]) } else { .StructOf(children.fields) }
    return Ok(DecodedField(field: types.Field(name:, kind:, nullable:), count: children.count + own))
  }

  let flat = decode_flat_type(data, type_id, table)?
  return Err(error.failure("a field of this type cannot have child fields")) when child_count != 0
  let kind = if encoding == null { flat } else { decode_dictionary_type(data, encoding, flat)? }
  let zone = if let .Timestamp(_, text) = kind { text ?? "" } else { "" }
  Ok(DecodedField(field: types.Field(name:, kind:, nullable:), count: own + text_cost(zone)))
}

pure decode_fields(data: Bytes, vector: Int, depth: Int, budget: Int) -> Result[DecodedFields, Error] {
  var used = 0
  let fields: List[types.Field] = collect {
    for i in range(fbmod.fb_vector_len(data, vector)?) {
      let position = fbmod.fb_resolve(data, fbmod.fb_vector_elem(vector, i, 4))?
      let decoded = decode_field(data, position, depth, budget - used)?
      used += decoded.count
      yield decoded.field
    }
  }

  Ok(DecodedFields(fields:, count: used))
}

## Decode a Schema FlatBuffer into fields.
export pure decode_schema_flatbuffer(data: Bytes) -> Result[List[types.Field], Error] {
  let root = decode_message_root(data)?
  let header_id = fbmod.fb_u8_field(data, root, 1)?
  return Err(error.failure("expected a Schema message")) when header_id != 1

  let schema = fbmod.fb_uoffset_field(data, root, 2)?
  return Err(error.failure("schema table is missing")) when schema == null
  decode_schema_table(data, schema)
}

## Decode a Schema table that stands at a known position of a FlatBuffer.
export pure decode_schema_table(data: Bytes, schema: Int) -> Result[List[types.Field], Error] {
  return Err(error.failure("big-endian streams are unsupported")) when fbmod.fb_i16_field(data, schema, 0)? != 0

  let _ = check_custom_metadata(data, schema, 2)?
  let vector = fbmod.fb_uoffset_field(data, schema, 1)?
  return Err(error.failure("schema fields vector is missing")) when vector == null

  # A field takes more than eight bytes: its offset, its table and the offset of its type.
  Ok(decode_fields(data, vector, 0, data.len() / 8)?.fields)
}

## A decoded record batch header.
export type DecodedHeader = {length: Int, nodes: List[FieldNodeMeta], metas: List[BufferMeta], body_length: Int}

## Decode a RecordBatch FlatBuffer into nodes and buffer metadata plus body length.
export pure decode_record_batch_header(data: Bytes) -> Result[DecodedHeader, Error] {
  let root = decode_message_root(data)?
  let header_id = fbmod.fb_u8_field(data, root, 1)?
  return Err(error.failure("expected a RecordBatch message")) when header_id != 3

  let rb = fbmod.fb_uoffset_field(data, root, 2)?
  return Err(error.failure("record batch table is missing")) when rb == null
  decode_batch_table(data, rb, fbmod.fb_i64_field(data, root, 3)?)
}

pure decode_batch_table(data: Bytes, rb: Int, body_length: Int) -> Result[DecodedHeader, Error] {
  guard fbmod.fb_uoffset_field(data, rb, 3)? == null else {
    return Err(error.failure("compressed record batches are unsupported"))
  }

  let length = fbmod.fb_i64_field(data, rb, 0)?
  let nodes_vec = fbmod.fb_uoffset_field(data, rb, 1)?
  return Err(error.failure("record batch nodes are missing")) when nodes_vec == null

  let node_count = fbmod.fb_vector_len(data, nodes_vec)?
  var i = 0
  let nodes: List[FieldNodeMeta] = collect {
    while i < node_count {
      let base = fbmod.fb_vector_elem(nodes_vec, i, 16)
      yield FieldNodeMeta(length: fbmod.fb_read_i64(data, base)?, null_count: fbmod.fb_read_i64(data, base + 8)?)
      i = i + 1
    }
  }

  let buffers_vec = fbmod.fb_uoffset_field(data, rb, 2)?
  return Err(error.failure("record batch buffers are missing")) when buffers_vec == null

  let buffer_count = fbmod.fb_vector_len(data, buffers_vec)?
  var j = 0
  let metas: List[BufferMeta] = collect {
    while j < buffer_count {
      let base = fbmod.fb_vector_elem(buffers_vec, j, 16)
      yield BufferMeta(offset: fbmod.fb_read_i64(data, base)?, length: fbmod.fb_read_i64(data, base + 8)?)
      j = j + 1
    }
  }

  Ok(DecodedHeader(length:, nodes:, metas:, body_length:))
}

## A framed IPC message.
export type FramedMessage = {metadata: Bytes, body: Bytes, next: Int}

## Read a framed IPC message at offset: returns metadata, body, and next offset.
export pure read_framed_message(data: Bytes, offset: Int) -> Result[FramedMessage, Error] {
  if offset < 0 or offset + 8 > data.len() {
    return Err(error.failure("truncated IPC message header"))
  }

  let cont = xcodec.unpack_u32_le(data, offset)?
  return Err(error.failure("invalid IPC continuation marker")) when cont != 4294967295

  let meta_len = xcodec.unpack_u32_le(data, offset + 4)?
  let meta_start = offset + 8
  if meta_len < 4 or meta_start + meta_len > data.len() {
    return Err(error.failure("IPC metadata length out of range"))
  }

  # The length includes the padding. Some readers let the body follow another length directly,
  # so guessing where it starts could give wrong values.
  return Err(error.failure("IPC metadata length is not a multiple of 8")) when meta_len % 8 != 0

  let body_start = meta_start + meta_len
  let root = fbmod.fb_root(data[meta_start..meta_start + meta_len])?
  let body_length = fbmod.fb_i64_field(data[meta_start..meta_start + meta_len], root, 3)?
  if body_length < 0 or body_length > data.len() - body_start {
    return Err(error.failure("IPC body length out of range"))
  }

  Ok(
    FramedMessage(
      metadata: data[meta_start..meta_start + meta_len],
      body: data[body_start..body_start + body_length],
      next: body_start + body_length,
    ),
  )
}

## Extract one buffer from the body by its metadata.
export pure extract_buffer(body: Bytes, meta: BufferMeta) -> Result[Bytes, Error] {
  if meta.offset < 0 or meta.offset > body.len() {
    return Err(error.failure("buffer metadata out of range"))
  }

  if meta.length < 0 or meta.length > body.len() - meta.offset {
    return Err(error.failure("buffer metadata out of range"))
  }

  Ok(body[meta.offset..meta.offset + meta.length])
}

pure validate_buffer_metas(body_len: Int, metas: List[BufferMeta]) -> Result[Unit, Error] {
  var cursor = 0
  for meta in metas {
    if meta.offset < 0 or meta.length < 0 {
      return Err(error.failure("buffer extent is negative"))
    }

    if meta.offset > body_len or meta.length > body_len - meta.offset {
      return Err(error.failure("buffer extent out of body bounds"))
    }

    if meta.offset % 8 != 0 {
      return Err(error.failure("buffer extent is not 8-byte aligned"))
    }

    if meta.offset < cursor {
      return Err(error.failure("buffer extents overlap or are out of order"))
    }

    cursor = meta.offset + meta.length
  }

  Ok(())
}

## Decode a column of integers of 1, 2, 4 or 8 bytes. An unsigned column of 8 bytes gives the
## signed words that U64Col holds.
export pure decode_integers(
  validity: Bytes,
  values: Bytes,
  length: Int,
  width: Int,
  signed: Bool,
) -> Result[List[Int?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  if values.len() < length * width {
    return Err(error.failure(f"int{width * 8} values buffer too short"))
  }

  var i = 0
  let out: List[Int?] = collect {
    if width <= 2 {
      let half = if ! signed { 65536 } else if width == 1 { 128 } else { 32768 }
      while i < length {
        if flags[i] {
          # Statements, because an if value costs about twice as much here on fefd5975.
          var word = values.byte_at(i * width) ?? 0
          if width == 2 { word += (values.byte_at(i * 2 + 1) ?? 0) * 256 }
          if word >= half { word -= half * 2 }
          yield word
        } else {
          yield null
        }

        i = i + 1
      }
    } else if width == 4 and ! signed {
      while i < length {
        if flags[i] { yield xcodec.unpack_u32_le(values, i * 4)? } else { yield null }
        i = i + 1
      }
    } else {
      while i < length {
        if flags[i] { yield bytes.unpack_signed(values, i * width, width, "little")? } else { yield null }
        i = i + 1
      }
    }
  }

  Ok(out)
}

## Decode a float32 or float64 column from validity and value buffers.
export pure decode_floats(validity: Bytes, values: Bytes, length: Int, width: Int) -> Result[List[Float?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  if values.len() < length * width {
    return Err(error.failure(f"float{width * 8} values buffer too short"))
  }

  let format = if width == 4 { "binary32" } else { "binary64" }
  var i = 0
  let out: List[Float?] = collect {
    while i < length {
      if flags[i] {
        yield bytes.unpack_float(values, i * width, format, "little")?
      } else {
        yield null
      }

      i = i + 1
    }
  }

  Ok(out)
}

## Decode a bool column from validity and value buffers.
export pure decode_bool_column(validity: Bytes, values: Bytes, length: Int) -> Result[List[Bool?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  let bits = xcodec.decode_validity_bitmap(values, length)?

  var i = 0
  let out: List[Bool?] = collect {
    while i < length {
      if flags[i] {
        yield bits[i]
      } else {
        yield null
      }

      i = i + 1
    }
  }

  Ok(out)
}

# The offsets of LENGTH values in a buffer of LIMIT items. An empty column may leave out its
# only offset, and PyArrow writes one past the data for an empty slice of a list column. The
# first offset of other columns need not be 0 either, because a slice may keep the whole data.
pure decode_offsets(offsets: Bytes, length: Int, limit: Int, what: Str) -> Result[List[Int], Error] {
  return Ok([0]) when length == 0 and offsets.is_empty()

  if offsets.len() < (length + 1) * 4 {
    return Err(error.failure(f"{what} offsets buffer too short"))
  }

  var last = xcodec.unpack_int32_le(offsets, 0)?
  if last < 0 or (last > limit and (length > 0 or what != "list")) {
    return Err(error.failure(f"{what} first offset out of range"))
  }

  return Ok([0]) when length == 0

  let out: List[Int] = collect {
    yield last
    for i in range(length) {
      let end = xcodec.unpack_int32_le(offsets, (i + 1) * 4)?
      return Err(error.failure(f"{what} offsets out of range")) when end < last or end > limit
      yield end
      last = end
    }
  }

  Ok(out)
}

## Decode a Utf8 column from validity, offsets and data buffers.
export pure decode_utf8_column(validity: Bytes, offsets: Bytes, data: Bytes, length: Int) -> Result[List[Str?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  let ends = decode_offsets(offsets, length, data.len(), "utf8")?
  let out: List[Str?] = collect {
    for i in range(length) {
      if flags[i] { yield data[ends[i]..ends[i + 1]] as Str } else { yield null }
    }
  }

  Ok(out)
}

pure decode_binary_column(validity: Bytes, offsets: Bytes, data: Bytes, length: Int) -> Result[List[Bytes?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  let ends = decode_offsets(offsets, length, data.len(), "binary")?
  let out: List[Bytes?] = collect {
    for i in range(length) {
      if flags[i] { yield data[ends[i]..ends[i + 1]] } else { yield null }
    }
  }

  Ok(out)
}

pure decode_fixed_column(validity: Bytes, values: Bytes, length: Int, width: Int) -> Result[List[Bytes?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?

  # A width is at most 2^31 and a length at most eight times the body, so this cannot overflow.
  return Err(error.failure("fixed-size binary values buffer too short")) when values.len() < length * width

  let out: List[Bytes?] = collect {
    for i in range(length) {
      if flags[i] { yield values[i * width..(i + 1) * width] } else { yield null }
    }
  }

  Ok(out)
}

# How many nodes and buffers a field takes, with those inside it.
type Layout = {nodes: Int, buffers: Int}

pure layout(kind: types.TypeId) -> Layout {
  var nodes = 1
  var buffers = layout_own(kind)
  for field in child_fields(kind) {
    let inner = layout(field.kind)
    nodes += inner.nodes
    buffers += inner.buffers
  }

  Layout(nodes:, buffers:)
}

# A record batch message whose buffer extents have been checked, and the dictionaries it uses.
type Source = {header: DecodedHeader, body: Bytes, dictionaries: Map[Int, List[Str?]]}

# A decoded column and the next unread node and buffer.
type DecodedColumn = {column: types.Column, node: Int, buffer: Int}

pure decode_column(source: Source, kind: types.TypeId, node_at: Int, buffer_at: Int) -> Result[DecodedColumn, Error] {
  let body = source.body
  let node = source.header.nodes[node_at]
  let length = node.length
  if node.null_count < 0 or node.null_count > length {
    return Err(error.failure("record batch null count out of range"))
  }

  return Err(error.failure("invalid node length")) when length > body.len() * 8

  let bitmap = extract_buffer(body, source.header.metas[buffer_at])?
  let validity = if bitmap.is_empty() and node.null_count == 0 {
    bytes.from_ints(repeat_int(255, xcodec.validity_byte_count(length)))?
  } else {
    bitmap
  }

  # A struct has no buffer of its own after the bitmap, so the next one may not exist.
  let values = if kind is .StructOf(_) { b"" } else { extract_buffer(body, source.header.metas[buffer_at + 1])? }
  var next_node = node_at + 1
  var next_buffer = buffer_at + layout_own(kind)
  let column: types.Column = match kind {
    types.Int8 => .I8Col(decode_integers(validity, values, length, 1, true)?),
    types.Int16 => .I16Col(decode_integers(validity, values, length, 2, true)?),
    types.Int32 => .I32Col(decode_integers(validity, values, length, 4, true)?),
    types.Int64 => .I64Col(decode_integers(validity, values, length, 8, true)?),
    types.UInt8 => .U8Col(decode_integers(validity, values, length, 1, false)?),
    types.UInt16 => .U16Col(decode_integers(validity, values, length, 2, false)?),
    types.UInt32 => .U32Col(decode_integers(validity, values, length, 4, false)?),
    types.UInt64 => .U64Col(decode_integers(validity, values, length, 8, false)?),
    types.Float32 => .F32Col(decode_floats(validity, values, length, 4)?),
    types.Float64 => .F64Col(decode_floats(validity, values, length, 8)?),
    types.BoolT => .BoolCol(decode_bool_column(validity, values, length)?),
    types.Date32 => .Date32Col(decode_integers(validity, values, length, 4, true)?),
    types.Date64 => .Date64Col(decode_integers(validity, values, length, 8, true)?),
    types.Time32(_) => .TimeCol(decode_integers(validity, values, length, 4, true)?),
    types.Time64(_) => .TimeCol(decode_integers(validity, values, length, 8, true)?),
    types.Timestamp(_, _) => .TimestampCol(decode_integers(validity, values, length, 8, true)?),
    types.DurationOf(_) => .DurationCol(decode_integers(validity, values, length, 8, true)?),
    types.FixedBinary(width) => .BinaryCol(decode_fixed_column(validity, values, length, width)?),
    types.Utf8 => .Utf8Col(
      decode_utf8_column(validity, values, extract_buffer(body, source.header.metas[buffer_at + 2])?, length)?,
    ),
    types.Binary => .BinaryCol(
      decode_binary_column(validity, values, extract_buffer(body, source.header.metas[buffer_at + 2])?, length)?,
    ),
    types.ListOf(item) => {
      let child = decode_column(source, item.kind, next_node, next_buffer)?
      next_node = child.node
      next_buffer = child.buffer
      let valid = xcodec.decode_validity_bitmap(validity, length)?
      let offsets = decode_offsets(values, length, types.column_length(child.column), "list")?
      (.ListCol)(types.ListData(valid:, offsets:, values: child.column))
    },
    types.StructOf(fields) => {
      let children: List[types.Column] = collect {
        for field in fields {
          return Err(error.failure("struct child length does not match the struct")) when source.header.nodes[next_node].length != length
          let child = decode_column(source, field.kind, next_node, next_buffer)?
          next_node = child.node
          next_buffer = child.buffer
          yield child.column
        }
      }

      (.StructCol)(types.StructData(valid: xcodec.decode_validity_bitmap(validity, length)?, children:))
    },
    types.DictUtf8(encoding) => {
      guard encoding.id in source.dictionaries else {
        return Err(error.failure("record batch uses a dictionary that has not been read"))
      }

      let width = index_width(encoding.index)
      let signed = width == 8 or encoding.index in [types.Int8, types.Int16, types.Int32]
      let indices = decode_integers(validity, values, length, width, signed)?
      (.DictCol)(types.DictData(indices:, dictionary: source.dictionaries[encoding.id]))
    },
  }

  guard types.column_null_count(column) == node.null_count else {
    return Err(error.failure("record batch null count does not match validity bitmap"))
  }

  Ok(DecodedColumn(column:, node: next_node, buffer: next_buffer))
}

# The buffers of a field without those inside it.
pure layout_own(kind: types.TypeId) -> Int {
  match kind {
    types.Utf8 | .Binary => 3
    types.StructOf(_) => 1
    else => 2
  }
}

pure index_width(kind: types.TypeId) -> Int {
  match kind {
    types.Int8 | .UInt8 => 1
    types.Int16 | .UInt16 => 2
    types.Int32 | .UInt32 => 4
    else => 8
  }
}

## Decode one record batch message (header + body) against the expected schema. DICTIONARIES
## holds the values of each dictionary read so far, by its id.
export pure decode_record_batch_message(
  header: DecodedHeader,
  body: Bytes,
  fields: List[types.Field],
  dictionaries: Map[Int, List[Str?]] = {},
) -> Result[types.RecordBatch, Error] {
  let expected = layout(.StructOf(fields))
  guard header.nodes.len() == expected.nodes - 1 else {
    return Err(error.failure("record batch node count does not match schema"))
  }

  return Err(error.failure("record batch length is negative")) when header.length < 0

  if header.body_length != body.len() {
    return Err(error.failure("record batch body length does not match metadata"))
  }

  if header.metas.len() != expected.buffers - 1 {
    return Err(error.failure("record batch has wrong buffer count"))
  }

  validate_buffer_metas(body.len(), header.metas)
  let source = Source(header:, body:, dictionaries:)
  var node = 0
  var buffer = 0
  let columns: List[types.Column] = collect {
    for field in fields {
      return Err(error.failure("record batch node length does not match batch length")) when header.nodes[node].length != header.length
      let decoded = decode_column(source, field.kind, node, buffer)?
      node = decoded.node
      buffer = decoded.buffer
      yield decoded.column
    }
  }

  let batch = types.RecordBatch(fields:, columns:, length: header.length)
  types.validate_batch(batch)
  Ok(batch)
}

## The values of one dictionary. A delta adds to the values read before under the same id.
export type DecodedDictionary = {id: Int, delta: Bool, values: List[Str?]}

# Whether a field, or one inside it, uses the dictionary ID.
pure uses_dictionary(fields: List[types.Field], id: Int) -> Bool {
  for field in fields {
    if let .DictUtf8(encoding) = field.kind {
      return true when encoding.id == id
    }

    return true when uses_dictionary(child_fields(field.kind), id)
  }

  false
}

## Decode a DictionaryBatch message for one of the dictionaries that FIELDS use.
export pure decode_dictionary_message(
  data: Bytes,
  body: Bytes,
  fields: List[types.Field],
) -> Result[DecodedDictionary, Error] {
  let root = decode_message_root(data)?
  let table = fbmod.fb_uoffset_field(data, root, 2)?
  return Err(error.failure("dictionary table is missing")) when table == null
  let id = fbmod.fb_i64_field(data, table, 0)?
  return Err(error.failure("dictionary id is not in the schema")) unless uses_dictionary(fields, id)
  let rb = fbmod.fb_uoffset_field(data, table, 1)?
  return Err(error.failure("record batch table is missing")) when rb == null

  let header = decode_batch_table(data, rb, fbmod.fb_i64_field(data, root, 3)?)?
  let batch = decode_record_batch_message(header, body, [types.Field("values", types.Utf8, true)])?
  let values = if let .Utf8Col(texts) = batch.columns[0] { texts } else { [] }
  Ok(DecodedDictionary(id:, delta: fbmod.fb_bool_field(data, table, 2)?, values:))
}

## The dictionaries after one more dictionary message.
export pure add_dictionary(
  dictionaries: Map[Int, List[Str?]],
  next: DecodedDictionary,
) -> Result[Map[Int, List[Str?]], Error] {
  var out = dictionaries
  if next.delta {
    return Err(error.failure("dictionary delta without a dictionary")) when next.id not in out
    out[next.id] += next.values
  } else {
    out[next.id] = next.values
  }

  Ok(out)
}

## Read the header kind of a framed message: 1 schema, 2 dictionary, 3 record batch.
export pure message_kind(framed: FramedMessage) -> Result[Int, Error] {
  fbmod.fb_u8_field(framed.metadata, fbmod.fb_root(framed.metadata)?, 1)
}

## A decoded IPC stream.
export type DecodedStream = {fields: List[types.Field], batches: List[types.RecordBatch]}

## Read an IPC stream: returns the schema fields and all record batches.
## The stream ends at its end marker, or without one at the end of the data; later bytes are ignored.
export pure read_stream(data: Bytes) -> Result[DecodedStream, Error] {
  guard data.len() >= 8 else {
    return Err(error.failure("IPC stream is empty"))
  }

  let first = read_framed_message(data, 0)?
  let fields = decode_schema_flatbuffer(first.metadata)?
  var offset = first.next
  var dictionaries: Map[Int, List[Str?]] = {}
  let batches: List[types.RecordBatch] = collect {
    while offset < data.len() {
      break when data.len() - offset >= 8 and data[offset..offset + 8].hex() == "ffffffff00000000"

      let framed = read_framed_message(data, offset)?
      offset = framed.next
      let header_id = message_kind(framed)?
      if header_id == 2 {
        dictionaries = add_dictionary(dictionaries, decode_dictionary_message(framed.metadata, framed.body, fields)?)?
        continue
      }

      return Err(error.failure("expected a RecordBatch message in stream")) when header_id != 3
      let header = decode_record_batch_header(framed.metadata)?
      yield decode_record_batch_message(header, framed.body, fields, dictionaries)?
    }
  }

  Ok(DecodedStream(fields:, batches:))
}
