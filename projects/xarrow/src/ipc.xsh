##! Arrow IPC stream writer and reader for the L1 primitive types.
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
export type FieldShell = {builder: fbmod.FbBuilder, pos: Int, name_slot: Int, type_slot: Int}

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

pure build_int_type_at(builder: fbmod.FbBuilder, slot: Int, bit_width: Int) -> Result[fbmod.FbBuilder, Error] {
  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_i32(b, -8)
  b = fbmod.fb_i32(b, bit_width)
  b = fbmod.fb_align(fbmod.fb_byte(b, 1), 4)
  let vt = fbmod.fb_write_vtable(b, 12, [4, 8])
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  fbmod.fb_patch(b, slot, pos)
}

# A type table whose only field is an int16 enum: FloatingPoint.precision, Date.unit
# or the unit of a Timestamp without a zone.
pure build_enum_type_at(builder: fbmod.FbBuilder, slot: Int, value: Int) -> Result[fbmod.FbBuilder, Error] {
  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_i32(b, -6)
  b = fbmod.fb_i16(b, value)
  let vt = fbmod.fb_write_vtable(b, 6, [4])
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  fbmod.fb_patch(b, slot, pos)
}

pure build_timestamp_type_at(
  builder: fbmod.FbBuilder,
  slot: Int,
  unit: types.TimeUnit,
  zone: Str?,
) -> Result[fbmod.FbBuilder, Error] {
  let code = match unit {
    types.Second => 0,
    types.Millisecond => 1,
    types.Microsecond => 2,
    types.Nanosecond => 3,
  }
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

pure build_field_shell(builder: fbmod.FbBuilder, nullable: Bool, type_id: Int) -> Result[FieldShell, Error] {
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
  let vt = fbmod.fb_write_vtable(b, 16, [4, 8, 10, 12])
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  Ok(FieldShell(builder: b, pos:, name_slot:, type_slot:))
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
  let schema_pos = b.buf.len()
  b = fbmod.fb_i32(b, -4)
  let fields_slot_result = fbmod.fb_placeholder(b)
  b = fields_slot_result.builder
  let fields_slot = fields_slot_result.pos
  let schema_vt = fbmod.fb_write_vtable(b, 8, [0, 4])
  b = fbmod.fb_set_soff(schema_vt.builder, schema_pos, schema_vt.pos)
  b = fbmod.fb_patch(b, header_slot, schema_pos)
  let vector_pos = b.buf.len()
  b = fbmod.fb_u32(b, fields.len())
  var i = 0
  let field_slots: List[Int] = collect {
    while i < fields.len() {
      let slot_result = fbmod.fb_placeholder(b)
      b = slot_result.builder
      yield slot_result.pos
      i = i + 1
    }
  }

  b = fbmod.fb_patch(b, fields_slot, vector_pos)
  var j = 0
  while j < fields.len() {
    let field = fields[j]
    let shell = build_field_shell(
      b,
      field.nullable,
      match field.kind {
        types.Int32 => 2,
        types.Int64 => 2,
        types.Float64 => 3,
        types.BoolT => 6,
        types.Utf8 => 5,
        types.Date32 => 8,
        types.Timestamp(_, _) => 10,
      },
    )?
    b = shell.builder
    b = build_string_at(b, shell.name_slot, field.name)?
    let type_result = match field.kind {
      types.Int32 => build_int_type_at(b, shell.type_slot, 32),
      types.Int64 => build_int_type_at(b, shell.type_slot, 64),
      types.Float64 => build_enum_type_at(b, shell.type_slot, 2),
      types.BoolT => build_empty_type_at(b, shell.type_slot),
      types.Utf8 => build_empty_type_at(b, shell.type_slot),
      types.Date32 => build_enum_type_at(b, shell.type_slot, 0),
      types.Timestamp(unit, zone) => build_timestamp_type_at(b, shell.type_slot, unit, zone),
    }
    b = type_result?
    b = fbmod.fb_patch(b, field_slots[j], shell.pos)
    j = j + 1
  }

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

## Split a column into Arrow buffers.
export pure split_column(col: types.Column) -> Result[ColumnBuffers, Error] {
  match col {
    types.I32Col(values) | .Date32Col(values) => {
      let validity = xcodec.encode_validity_bitmap([v != null for v in values])?
      let parts: List[Bytes] = collect {
        for v in values {
          yield xcodec.pack_int32_le(if v == null { 0 } else { v })?
        }
      }

      Ok(ColumnBuffers(validity, [bytes.concat(parts)]))
    }
    types.I64Col(values) | .TimestampCol(values) => {
      let validity = xcodec.encode_validity_bitmap([v != null for v in values])?
      let parts: List[Bytes] = collect {
        for v in values {
          yield xcodec.pack_int64_le(if v == null { 0 } else { v })?
        }
      }

      Ok(ColumnBuffers(validity, [bytes.concat(parts)]))
    }
    types.F64Col(values) => {
      let validity = xcodec.encode_validity_bitmap([v != null for v in values])?
      let parts: List[Bytes] = collect {
        for v in values {
          yield xcodec.pack_float64_le(if v == null { 0.0 } else { v })?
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
      var offsets = []
      var total = 0
      var data_parts = []
      for v in values {
        offsets += [total]
        if v != null {
          let raw = bytes.from_text(v)?
          data_parts += [raw]
          total = total + raw.len()
        }
      }

      offsets += [total]
      var offset_parts = [xcodec.pack_int32_le(off)? for off in offsets]
      Ok(
        ColumnBuffers(
          validity,
          [bytes.concat(offset_parts), bytes.concat(data_parts)],
        ),
      )
    }
  }
}

## Assemble the record-batch body: buffers in order, each padded to an 8-byte boundary.
export pure build_body(batch: types.RecordBatch) -> Result[BodyAssembly, Error] {
  var chunks = []
  var metas: List[BufferMeta] = []
  var cursor = 0
  for col in batch.columns {
    let split = split_column(col)?
    let all = [split.validity, @split.values]
    for buf in all {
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
  var nodes: List[FieldNodeMeta] = [
    FieldNodeMeta(length: types.column_length(col), null_count: types.column_null_count(col))
    for col in batch.columns
  ]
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

# Read a field's type. Every parameter this library cannot represent is an error, because
# reading the values under another type would return wrong numbers without a warning.
pure decode_type(data: Bytes, field_pos: Int) -> Result[types.TypeId, Error] {
  guard fbmod.fb_uoffset_field(data, field_pos, 4)? == null else {
    return Err(error.failure("dictionary-encoded fields are unsupported"))
  }

  if let children = fbmod.fb_uoffset_field(data, field_pos, 5)? {
    return Err(error.failure("nested fields are unsupported")) when fbmod.fb_vector_len(data, children)? != 0
  }

  let type_id = fbmod.fb_u8_field(data, field_pos, 2)?
  let table = fbmod.fb_uoffset_field(data, field_pos, 3)?
  return Err(error.failure("field type table is missing")) when table == null

  match type_id {
    2 => {
      return Err(error.failure("unsigned integers are unsupported")) unless fbmod.fb_bool_field(data, table, 1)
      match fbmod.fb_i32_field(data, table, 0)? {
        32 => Ok(types.Int32)
        64 => Ok(types.Int64)
        else => Err(error.failure("unsupported integer bit width"))
      }
    }
    3 => {
      return Ok(types.Float64) when fbmod.fb_i16_field(data, table, 0)? == 2
      Err(error.failure("unsupported floating-point precision"))
    }
    5 => Ok(types.Utf8)
    6 => Ok(types.BoolT)
    8 => {
      let slot = fbmod.fb_table_field(data, table, 0)?
      return Err(error.failure("date64 is unsupported")) when slot == null or fbmod.fb_i16_field(data, table, 0)? == 1
      return Ok(types.Date32) when fbmod.fb_i16_field(data, table, 0)? == 0
      Err(error.failure("invalid date unit"))
    }
    10 => {
      let code = fbmod.fb_i16_field(data, table, 0)?
      return Err(error.failure("invalid timestamp unit")) when code < 0 or code >= TIME_UNITS.len()

      let zone = fbmod.fb_string_field(data, table, 1)?
      Ok(.Timestamp(TIME_UNITS[code], if zone == "" { null } else { zone }))
    }
    else => Err(error.failure("unsupported type id in schema"))
  }
}

## Decode a Schema FlatBuffer into fields.
export pure decode_schema_flatbuffer(data: Bytes) -> Result[List[types.Field], Error] {
  let root = fbmod.fb_root(data)?
  let version = fbmod.fb_i16_field(data, root, 0)?
  return Err(error.failure("unsupported metadata version")) when version != METADATA_VERSION

  let header_id = fbmod.fb_u8_field(data, root, 1)?
  return Err(error.failure("expected a Schema message")) when header_id != 1

  let schema = fbmod.fb_uoffset_field(data, root, 2)?
  return Err(error.failure("schema table is missing")) when schema == null
  return Err(error.failure("big-endian streams are unsupported")) when fbmod.fb_i16_field(data, schema, 0)? != 0

  let vector = fbmod.fb_uoffset_field(data, schema, 1)?
  return Err(error.failure("schema fields vector is missing")) when vector == null

  let count = fbmod.fb_vector_len(data, vector)?
  var i = 0
  let fields: List[types.Field] = collect {
    while i < count {
      let slot = fbmod.fb_vector_elem(vector, i, 4)
      let field_pos = fbmod.fb_resolve(data, slot)?
      let name = fbmod.fb_string_field(data, field_pos, 0)?
      let nullable = fbmod.fb_bool_field(data, field_pos, 1)?
      let kind = decode_type(data, field_pos)?
      yield types.Field(name: name ?? "", kind:, nullable:)
      i = i + 1
    }
  }

  Ok(fields)
}

## A decoded record batch header.
export type DecodedHeader = {length: Int, nodes: List[FieldNodeMeta], metas: List[BufferMeta], body_length: Int}

## Decode a RecordBatch FlatBuffer into nodes and buffer metadata plus body length.
export pure decode_record_batch_header(data: Bytes) -> Result[DecodedHeader, Error] {
  let root = fbmod.fb_root(data)?
  let version = fbmod.fb_i16_field(data, root, 0)?
  return Err(error.failure("unsupported metadata version")) when version != METADATA_VERSION

  let header_id = fbmod.fb_u8_field(data, root, 1)?
  return Err(error.failure("expected a RecordBatch message")) when header_id != 3

  let body_length = fbmod.fb_i64_field(data, root, 3)?
  let rb = fbmod.fb_uoffset_field(data, root, 2)?
  return Err(error.failure("record batch table is missing")) when rb == null
  if fbmod.fb_uoffset_field(data, rb, 3)? != null {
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

  let padded_meta_len = (meta_len + 7) / 8 * 8
  let body_start = meta_start + padded_meta_len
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

## Decode an int column from validity and value buffers.
export pure decode_int_column(validity: Bytes, values: Bytes, length: Int) -> Result[List[Int?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  if values.len() < length * 4 {
    return Err(error.failure("int32 values buffer too short"))
  }

  var i = 0
  let out: List[Int?] = collect {
    while i < length {
      if flags[i] {
        yield xcodec.unpack_int32_le(values, i * 4)?
      } else {
        yield null
      }

      i = i + 1
    }
  }

  Ok(out)
}

## Decode an int64 column from validity and value buffers.
export pure decode_int64_column(validity: Bytes, values: Bytes, length: Int) -> Result[List[Int?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  if values.len() < length * 8 {
    return Err(error.failure("int64 values buffer too short"))
  }

  var i = 0
  let out: List[Int?] = collect {
    while i < length {
      if flags[i] {
        yield xcodec.unpack_int64_le(values, i * 8)?
      } else {
        yield null
      }

      i = i + 1
    }
  }

  Ok(out)
}

## Decode a float64 column from validity and value buffers.
export pure decode_float_column(validity: Bytes, values: Bytes, length: Int) -> Result[List[Float?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  if values.len() < length * 8 {
    return Err(error.failure("float64 values buffer too short"))
  }

  var i = 0
  let out: List[Float?] = collect {
    while i < length {
      if flags[i] {
        yield xcodec.unpack_float64_le(values, i * 8)?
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

## Decode a Utf8 column from validity, offsets and data buffers.
## An empty column may leave out its only offset.
export pure decode_utf8_column(validity: Bytes, offsets: Bytes, data: Bytes, length: Int) -> Result[List[Str?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  return Ok([]) when length == 0 and offsets.is_empty()

  if offsets.len() < (length + 1) * 4 {
    return Err(error.failure("utf8 offsets buffer too short"))
  }

  let first_offset = xcodec.unpack_int32_le(offsets, 0)?
  if first_offset < 0 or first_offset > data.len() {
    return Err(error.failure("utf8 first offset out of range"))
  }

  var out: List[Str?] = []
  var i = 0
  while i < length {
    let start = xcodec.unpack_int32_le(offsets, i * 4)?
    let end = xcodec.unpack_int32_le(offsets, (i + 1) * 4)?
    if start < 0 or end < start or end > data.len() {
      return Err(error.failure("utf8 offsets out of range"))
    }

    if flags[i] {
      out += [data[start..end] as Str]
    } else {
      out += [null]
    }

    i = i + 1
  }

  Ok(out)
}

## Decode one record batch message (header + body) against the expected schema.
export pure decode_record_batch_message(
  header: DecodedHeader,
  body: Bytes,
  fields: List[types.Field],
) -> Result[types.RecordBatch, Error] {
  guard header.nodes.len() == fields.len() else {
    return Err(error.failure("record batch node count does not match schema"))
  }

  return Err(error.failure("record batch length is negative")) when header.length < 0

  if header.body_length != body.len() {
    return Err(error.failure("record batch body length does not match metadata"))
  }

  let strings = [field for field in fields if field.kind == .Utf8]
  if header.metas.len() != fields.len() * 2 + strings.len() {
    return Err(error.failure("record batch has wrong buffer count"))
  }

  validate_buffer_metas(body.len(), header.metas)
  var cursor = 0
  var i = 0
  let columns: List[types.Column] = collect {
    while i < fields.len() {
      let field = fields[i]
      let node = header.nodes[i]
      if node.length != header.length {
        return Err(error.failure("record batch node length does not match batch length"))
      }

      if node.null_count < 0 or node.null_count > node.length {
        return Err(error.failure("record batch null count out of range"))
      }

      return Err(error.failure("invalid node length")) when node.length > body.len() * 8
      let bitmap_meta = header.metas[cursor]
      let bitmap = extract_buffer(body, bitmap_meta)?
      let validity_len = xcodec.validity_byte_count(node.length)
      let validity = if bitmap.is_empty() and node.null_count == 0 {
        bytes.from_ints(repeat_int(255, validity_len))?
      } else {
        bitmap
      }

      cursor = cursor + 1
      match field.kind {
        types.Int32 => {
          let values = extract_buffer(body, header.metas[cursor])?
          cursor = cursor + 1
          yield .I32Col(decode_int_column(validity, values, node.length)?)
        }
        types.Int64 => {
          let values = extract_buffer(body, header.metas[cursor])?
          cursor = cursor + 1
          yield .I64Col(decode_int64_column(validity, values, node.length)?)
        }
        types.Float64 => {
          let values = extract_buffer(body, header.metas[cursor])?
          cursor = cursor + 1
          yield .F64Col(decode_float_column(validity, values, node.length)?)
        }
        types.BoolT => {
          let values = extract_buffer(body, header.metas[cursor])?
          cursor = cursor + 1
          yield .BoolCol(decode_bool_column(validity, values, node.length)?)
        }
        types.Utf8 => {
          let offsets = extract_buffer(body, header.metas[cursor])?
          cursor = cursor + 1
          let data = extract_buffer(body, header.metas[cursor])?
          cursor = cursor + 1
          yield .Utf8Col(decode_utf8_column(validity, offsets, data, node.length)?)
        }
        types.Date32 => {
          let values = extract_buffer(body, header.metas[cursor])?
          cursor = cursor + 1
          yield .Date32Col(decode_int_column(validity, values, node.length)?)
        }
        types.Timestamp(_, _) => {
          let values = extract_buffer(body, header.metas[cursor])?
          cursor = cursor + 1
          yield .TimestampCol(decode_int64_column(validity, values, node.length)?)
        }
      }

      i = i + 1
    }
  }

  for index in range(columns.len()) {
    guard types.column_null_count(columns[index]) == header.nodes[index].null_count else {
      return Err(error.failure("record batch null count does not match validity bitmap"))
    }
  }

  let batch = types.RecordBatch(fields:, columns:, length: header.length)
  types.validate_batch(batch)
  Ok(batch)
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
  let batches: List[types.RecordBatch] = collect {
    while offset < data.len() {
      break when data.len() - offset >= 8 and data[offset..offset + 8].hex() == "ffffffff00000000"

      let framed = read_framed_message(data, offset)?
      let header_id = fbmod.fb_u8_field(framed.metadata, fbmod.fb_root(framed.metadata)?, 1)?
      if header_id != 3 {
        return Err(error.failure("expected a RecordBatch message in stream"))
      }

      let header = decode_record_batch_header(framed.metadata)?
      yield decode_record_batch_message(header, framed.body, fields)?
      offset = framed.next
    }
  }

  Ok(DecodedStream(fields:, batches:))
}
