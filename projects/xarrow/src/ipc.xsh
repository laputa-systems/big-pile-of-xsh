##! Arrow IPC stream writer and reader for the L1 primitive types.
use src.codec as xcodec
use src.fb as fbmod
use src.types

## The metadata version written by this implementation (V5).
export const METADATA_VERSION: Int = 4

## One Buffer metadata entry.
export type BufferMeta = {offset: Int, length: Int}

## One FieldNode metadata entry.
export type FieldNodeMeta = {length: Int, null_count: Int}

## A column split into Arrow buffers: validity, then value buffers (Utf8: offsets, data).
export type ColumnBuffers = {validity: Bytes, values: List[Bytes], null_count: Int}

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
  b = fbmod.fb_byte(b, 1)
  let vt = fbmod.fb_write_vtable(b, 12, [4, 8])
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  fbmod.fb_patch(b, slot, pos)
}

pure build_float_type_at(builder: fbmod.FbBuilder, slot: Int) -> Result[fbmod.FbBuilder, Error] {
  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_i32(b, -6)
  b = fbmod.fb_i16(b, 2)
  let vt = fbmod.fb_write_vtable(b, 6, [4])
  b = fbmod.fb_set_soff(vt.builder, pos, vt.pos)
  fbmod.fb_patch(b, slot, pos)
}

pure build_empty_type_at(builder: fbmod.FbBuilder, slot: Int) -> Result[fbmod.FbBuilder, Error] {
  var b = fbmod.fb_align(builder, 4)
  let pos = b.buf.len()
  b = fbmod.fb_i32(b, 0)
  fbmod.fb_patch(b, slot, pos)
}

pure build_field_shell(builder: fbmod.FbBuilder, name: Str, nullable: Bool, type_id: Int) -> Result[FieldShell, Error] {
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
  Ok(FieldShell(builder: b, pos: pos, name_slot: name_slot, type_slot: type_slot))
}

## Write an IPC stream message: continuation, metadata length, padded metadata, body.
export pure write_ipc_message(metadata: Bytes, body: Bytes) -> Result[Bytes, Error] {
  let meta_len = metadata.len()
  let padded_meta_len = (meta_len + 7) / 8 * 8
  var parts: List[Bytes] = []
  parts += [xcodec.pack_u32_le(4294967295)?]
  parts += [xcodec.pack_u32_le(meta_len)?]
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
  b = fbmod.fb_i64(b, 0)
  b = fbmod.fb_byte(b, 0)
  b = fbmod.fb_byte(b, 0)
  b = fbmod.fb_byte(b, 0)
  b = fbmod.fb_byte(b, 0)
  let msg_vt = fbmod.fb_write_vtable(b, 24, [4, 6, 8, 12])
  b = fbmod.fb_set_soff(msg_vt.builder, msg_table_pos, msg_vt.pos)
  let union_pos = b.buf.len()
  b = fbmod.fb_i32(b, -6)
  b = fbmod.fb_i16(b, 1)
  let union_value_slot_result = fbmod.fb_placeholder(b)
  b = union_value_slot_result.builder
  let union_value_slot = union_value_slot_result.pos
  let union_vt = fbmod.fb_write_vtable(b, 10, [4, 6])
  b = fbmod.fb_set_soff(union_vt.builder, union_pos, union_vt.pos)
  b = fbmod.fb_patch(b, header_slot, union_pos)
  let schema_pos = b.buf.len()
  b = fbmod.fb_i32(b, -4)
  let fields_slot_result = fbmod.fb_placeholder(b)
  b = fields_slot_result.builder
  let fields_slot = fields_slot_result.pos
  let schema_vt = fbmod.fb_write_vtable(b, 8, [4])
  b = fbmod.fb_set_soff(schema_vt.builder, schema_pos, schema_vt.pos)
  b = fbmod.fb_patch(b, union_value_slot, schema_pos)
  let vector_pos = b.buf.len()
  b = fbmod.fb_u32(b, fields.len())
  var field_slots: List[Int] = []
  var i = 0
  while i < fields.len() {
    let slot_result = fbmod.fb_placeholder(b)
    b = slot_result.builder
    field_slots += [slot_result.pos]
    i = i + 1
  }

  b = fbmod.fb_patch(b, fields_slot, vector_pos)
  var j = 0
  while j < fields.len() {
    let field = fields[j]
    let shell = build_field_shell(
      b,
      field.name,
      field.nullable,
      match field.kind {
        types.Int32 => 2,
        types.Int64 => 2,
        types.Float64 => 3,
        types.BoolT => 6,
        types.Utf8 => 5,
      },
    )?
    b = shell.builder
    b = build_string_at(b, shell.name_slot, field.name)?
    let type_result = match field.kind {
      types.Int32 => build_int_type_at(b, shell.type_slot, 32),
      types.Int64 => build_int_type_at(b, shell.type_slot, 64),
      types.Float64 => build_float_type_at(b, shell.type_slot),
      types.BoolT => build_empty_type_at(b, shell.type_slot),
      types.Utf8 => build_empty_type_at(b, shell.type_slot),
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
  var out: List[Int] = []
  var i = 0
  while i < count {
    out += [value]
    i = i + 1
  }

  out
}

## Validity flags for an int column.
export pure validity_flags(values: List[Int?]) -> List[Bool] {
  var flags: List[Bool] = []
  for v in values {
    flags += [v != null]
  }

  flags
}

## Validity flags for a float column.
export pure validity_flags_float(values: List[Float?]) -> List[Bool] {
  var flags: List[Bool] = []
  for v in values {
    flags += [v != null]
  }

  flags
}

## Validity flags for a bool column.
export pure validity_flags_bool(values: List[Bool?]) -> List[Bool] {
  var flags: List[Bool] = []
  for v in values {
    flags += [v != null]
  }

  flags
}

## Validity flags for a string column.
export pure validity_flags_str(values: List[Str?]) -> List[Bool] {
  var flags: List[Bool] = []
  for v in values {
    flags += [v != null]
  }

  flags
}

## Count nulls in an int column.
export pure count_nulls_int(values: List[Int?]) -> Int {
  var count = 0
  for v in values {
    if v == null {
      count = count + 1
    }
  }

  count
}

## Count nulls in a float column.
export pure count_nulls_float(values: List[Float?]) -> Int {
  var count = 0
  for v in values {
    if v == null {
      count = count + 1
    }
  }

  count
}

## Count nulls in a bool column.
export pure count_nulls_bool(values: List[Bool?]) -> Int {
  var count = 0
  for v in values {
    if v == null {
      count = count + 1
    }
  }

  count
}

## Count nulls in a string column.
export pure count_nulls_str(values: List[Str?]) -> Int {
  var count = 0
  for v in values {
    if v == null {
      count = count + 1
    }
  }

  count
}

## Split a column into Arrow buffers.
export pure split_column(col: types.Column) -> Result[ColumnBuffers, Error] {
  match col {
    types.I32Col(values) => {
      let validity = xcodec.encode_validity_bitmap(validity_flags(values))?
      var parts: List[Bytes] = []
      for v in values {
        parts += [xcodec.pack_int32_le(if v == null { 0 } else { v ?? 0 })?]
      }

      Ok(ColumnBuffers(validity: validity, values: [bytes.concat(parts)], null_count: count_nulls_int(values)))
    }
    types.I64Col(values) => {
      let validity = xcodec.encode_validity_bitmap(validity_flags(values))?
      var parts: List[Bytes] = []
      for v in values {
        parts += [xcodec.pack_int64_le(if v == null { 0 } else { v ?? 0 })?]
      }

      Ok(ColumnBuffers(validity: validity, values: [bytes.concat(parts)], null_count: count_nulls_int(values)))
    }
    types.F64Col(values) => {
      let validity = xcodec.encode_validity_bitmap(validity_flags_float(values))?
      var parts: List[Bytes] = []
      for v in values {
        parts += [xcodec.pack_float64_le(if v == null { 0.0 } else { v ?? 0.0 })?]
      }

      Ok(ColumnBuffers(validity: validity, values: [bytes.concat(parts)], null_count: count_nulls_float(values)))
    }
    types.BoolCol(values) => {
      let validity = xcodec.encode_validity_bitmap(validity_flags_bool(values))?
      var parts: List[Bytes] = []
      for v in values {
        parts += [xcodec.pack_bool(if v == null { false } else { v ?? false })?]
      }

      Ok(ColumnBuffers(validity: validity, values: [bytes.concat(parts)], null_count: count_nulls_bool(values)))
    }
    types.Utf8Col(values) => {
      let validity = xcodec.encode_validity_bitmap(validity_flags_str(values))?
      var offsets: List[Int] = []
      var total = 0
      var data_parts: List[Bytes] = []
      for v in values {
        offsets += [total]
        if v != null {
          let raw = bytes.from_text(v ?? "")?
          data_parts += [raw]
          total = total + raw.len()
        }
      }

      offsets += [total]
      var offset_parts: List[Bytes] = []
      for off in offsets {
        offset_parts += [xcodec.pack_int32_le(off)?]
      }

      Ok(
        ColumnBuffers(
          validity: validity,
          values: [bytes.concat(offset_parts), bytes.concat(data_parts)],
          null_count: count_nulls_str(values),
        ),
      )
    }
  }
}

## Assemble the record-batch body: buffers in order, each padded to an 8-byte boundary.
export pure build_body(batch: types.RecordBatch) -> Result[BodyAssembly, Error] {
  var chunks: List[Bytes] = []
  var metas: List[BufferMeta] = []
  var cursor = 0
  for col in batch.columns {
    let split = split_column(col)?
    let all: List[Bytes] = [split.validity] + split.values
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

  Ok(BodyAssembly(body: bytes.concat(chunks), metas: metas))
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
  b = fbmod.fb_i64(b, body_length)
  b = fbmod.fb_byte(b, 0)
  b = fbmod.fb_byte(b, 0)
  b = fbmod.fb_byte(b, 0)
  b = fbmod.fb_byte(b, 0)
  let msg_vt = fbmod.fb_write_vtable(b, 24, [4, 6, 8, 12])
  b = fbmod.fb_set_soff(msg_vt.builder, msg_table_pos, msg_vt.pos)
  let union_pos = b.buf.len()
  b = fbmod.fb_i32(b, -6)
  b = fbmod.fb_i16(b, 3)
  let union_value_slot_result = fbmod.fb_placeholder(b)
  b = union_value_slot_result.builder
  let union_value_slot = union_value_slot_result.pos
  let union_vt = fbmod.fb_write_vtable(b, 10, [4, 6])
  b = fbmod.fb_set_soff(union_vt.builder, union_pos, union_vt.pos)
  b = fbmod.fb_patch(b, header_slot, union_pos)
  let rb_pos = b.buf.len()
  b = fbmod.fb_i32(b, -24)
  b = fbmod.fb_i64(b, batch.length)
  let nodes_slot_result = fbmod.fb_placeholder(b)
  b = nodes_slot_result.builder
  let nodes_slot = nodes_slot_result.pos
  let buffers_slot_result = fbmod.fb_placeholder(b)
  b = buffers_slot_result.builder
  let buffers_slot = buffers_slot_result.pos
  b = fbmod.fb_byte(b, 0)
  b = fbmod.fb_byte(b, 0)
  let rb_vt = fbmod.fb_write_vtable(b, 28, [4, 12, 16])
  b = fbmod.fb_set_soff(rb_vt.builder, rb_pos, rb_vt.pos)
  b = fbmod.fb_patch(b, union_value_slot, rb_pos)
  var nodes: List[FieldNodeMeta] = []
  for col in batch.columns {
    nodes += [FieldNodeMeta(length: types.column_length(col), null_count: types.column_null_count(col))]
  }

  let nodes_vec_pos = b.buf.len()
  b = fbmod.fb_u32(b, nodes.len())
  var i = 0
  while i < nodes.len() {
    b = fbmod.fb_i64(b, nodes[i].length)
    b = fbmod.fb_i64(b, nodes[i].null_count)
    i = i + 1
  }

  b = fbmod.fb_patch(b, nodes_slot, nodes_vec_pos)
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
  types.validate_batch(batch)?
  let assembled = build_body(batch)?
  let metadata = build_record_batch_flatbuffer(batch, assembled.body.len(), assembled.metas)?
  write_ipc_message(metadata, assembled.body)
}

## Write a full IPC stream: schema message followed by one message per batch.
export pure write_stream(fields: List[types.Field], batches: List[types.RecordBatch]) -> Result[Bytes, Error] {
  var parts: List[Bytes] = []
  parts += [write_schema_message(fields)?]
  for batch in batches {
    parts += [write_record_batch_message(batch)?]
  }

  Ok(bytes.concat(parts))
}

## Decode a Schema FlatBuffer into fields.
export pure decode_schema_flatbuffer(data: Bytes) -> Result[List[types.Field], Error] {
  let root = fbmod.fb_root(data)?
  let version = fbmod.fb_i16_field(data, root, 0)?
  if version != 4 {
    return Err(error.failure("unsupported metadata version"))
  }

  let header_id = fbmod.fb_i16_field(data, root, 1)?
  if header_id != 1 {
    return Err(error.failure("expected a Schema message"))
  }

  let header = fbmod.fb_uoffset_field(data, root, 2)?
  if header == null {
    return Err(error.failure("schema header is missing"))
  }

  let schema = fbmod.fb_uoffset_field(data, header ?? 0, 1)?
  if schema == null {
    return Err(error.failure("schema table is missing"))
  }

  let vector = fbmod.fb_uoffset_field(data, schema ?? 0, 0)?
  if vector == null {
    return Err(error.failure("schema fields vector is missing"))
  }

  let count = fbmod.fb_vector_len(data, vector ?? 0)?
  var fields: List[types.Field] = []
  var i = 0
  while i < count {
    let slot = fbmod.fb_vector_elem(vector ?? 0, i, 4)
    let field_pos = fbmod.fb_resolve(data, slot)?
    let name = fbmod.fb_string_field(data, field_pos, 0)?
    let nullable = fbmod.fb_bool_field(data, field_pos, 1)?
    let type_id = fbmod.fb_i16_field(data, field_pos, 2)?
    let type_pos = fbmod.fb_uoffset_field(data, field_pos, 3)?
    var kind: types.TypeId = types.Int32
    if type_id == 2 {
      let width = fbmod.fb_i32_field(data, type_pos ?? 0, 0)?
      if width == 32 {
        kind = types.Int32
      } else if width == 64 {
        kind = types.Int64
      } else {
        return Err(error.failure("unsupported integer bit width"))
      }
    } else if type_id == 3 {
      kind = types.Float64
    } else if type_id == 5 {
      kind = types.Utf8
    } else if type_id == 6 {
      kind = types.BoolT
    } else {
      return Err(error.failure("unsupported type id in schema"))
    }

    fields += [types.Field(name: name ?? "", kind: kind, nullable: nullable)]
    i = i + 1
  }

  Ok(fields)
}

## A decoded record batch header.
export type DecodedHeader = {length: Int, nodes: List[FieldNodeMeta], metas: List[BufferMeta], body_length: Int}

## Decode a RecordBatch FlatBuffer into nodes and buffer metadata plus body length.
export pure decode_record_batch_header(data: Bytes) -> Result[DecodedHeader, Error] {
  let root = fbmod.fb_root(data)?
  let header_id = fbmod.fb_i16_field(data, root, 1)?
  if header_id != 3 {
    return Err(error.failure("expected a RecordBatch message"))
  }

  let body_length = fbmod.fb_i64_field(data, root, 3)?
  let header = fbmod.fb_uoffset_field(data, root, 2)?
  if header == null {
    return Err(error.failure("record batch header is missing"))
  }

  let rb = fbmod.fb_uoffset_field(data, header ?? 0, 1)?
  if rb == null {
    return Err(error.failure("record batch table is missing"))
  }

  let length = fbmod.fb_i64_field(data, rb ?? 0, 0)?
  let nodes_vec = fbmod.fb_uoffset_field(data, rb ?? 0, 1)?
  if nodes_vec == null {
    return Err(error.failure("record batch nodes are missing"))
  }

  let node_count = fbmod.fb_vector_len(data, nodes_vec ?? 0)?
  var nodes: List[FieldNodeMeta] = []
  var i = 0
  while i < node_count {
    let base = fbmod.fb_vector_elem(nodes_vec ?? 0, i, 16)
    nodes += [FieldNodeMeta(length: fbmod.fb_read_i64(data, base)?, null_count: fbmod.fb_read_i64(data, base + 8)?)]
    i = i + 1
  }

  let buffers_vec = fbmod.fb_uoffset_field(data, rb ?? 0, 2)?
  if buffers_vec == null {
    return Err(error.failure("record batch buffers are missing"))
  }

  let buffer_count = fbmod.fb_vector_len(data, buffers_vec ?? 0)?
  var metas: List[BufferMeta] = []
  var j = 0
  while j < buffer_count {
    let base = fbmod.fb_vector_elem(buffers_vec ?? 0, j, 16)
    metas += [BufferMeta(offset: fbmod.fb_read_i64(data, base)?, length: fbmod.fb_read_i64(data, base + 8)?)]
    j = j + 1
  }

  Ok(DecodedHeader(length: length, nodes: nodes, metas: metas, body_length: body_length))
}

## A framed IPC message.
export type FramedMessage = {metadata: Bytes, body: Bytes, next: Int}

## Read a framed IPC message at offset: returns metadata, body, and next offset.
export pure read_framed_message(data: Bytes, offset: Int) -> Result[FramedMessage, Error] {
  if offset < 0 or offset + 8 > data.len() {
    return Err(error.failure("truncated IPC message header"))
  }

  let cont = xcodec.unpack_u32_le(data, offset)?
  if cont != 4294967295 {
    return Err(error.failure("invalid IPC continuation marker"))
  }

  let meta_len = xcodec.unpack_u32_le(data, offset + 4)?
  let meta_start = offset + 8
  if meta_len < 4 or meta_start + meta_len > data.len() {
    return Err(error.failure("IPC metadata length out of range"))
  }

  let padded_meta_len = (meta_len + 7) / 8 * 8
  let body_start = meta_start + padded_meta_len
  let root = fbmod.fb_root(data[meta_start..meta_start + meta_len])?
  let _ = root
  let body_length = fbmod.fb_i64_field(data[meta_start..meta_start + meta_len], root, 3)?
  if body_start + body_length > data.len() {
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
  if meta.offset < 0 or meta.length < 0 or meta.offset + meta.length > body.len() {
    return Err(error.failure("buffer metadata out of range"))
  }

  Ok(body[meta.offset..meta.offset + meta.length])
}

## Decode an int column from validity and value buffers.
export pure decode_int_column(validity: Bytes, values: Bytes, length: Int) -> Result[List[Int?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  if values.len() < length * 4 {
    return Err(error.failure("int32 values buffer too short"))
  }

  var out: List[Int?] = []
  var i = 0
  while i < length {
    if flags[i] {
      out += [xcodec.unpack_int32_le(values, i * 4)?]
    } else {
      out += [null]
    }

    i = i + 1
  }

  Ok(out)
}

## Decode an int64 column from validity and value buffers.
export pure decode_int64_column(validity: Bytes, values: Bytes, length: Int) -> Result[List[Int?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  if values.len() < length * 8 {
    return Err(error.failure("int64 values buffer too short"))
  }

  var out: List[Int?] = []
  var i = 0
  while i < length {
    if flags[i] {
      out += [xcodec.unpack_int64_le(values, i * 8)?]
    } else {
      out += [null]
    }

    i = i + 1
  }

  Ok(out)
}

## Decode a float64 column from validity and value buffers.
export pure decode_float_column(validity: Bytes, values: Bytes, length: Int) -> Result[List[Float?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  if values.len() < length * 8 {
    return Err(error.failure("float64 values buffer too short"))
  }

  var out: List[Float?] = []
  var i = 0
  while i < length {
    if flags[i] {
      out += [xcodec.unpack_float64_le(values, i * 8)?]
    } else {
      out += [null]
    }

    i = i + 1
  }

  Ok(out)
}

## Decode a bool column from validity and value buffers.
export pure decode_bool_column(validity: Bytes, values: Bytes, length: Int) -> Result[List[Bool?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  if values.len() < length {
    return Err(error.failure("bool values buffer too short"))
  }

  var out: List[Bool?] = []
  var i = 0
  while i < length {
    if flags[i] {
      let byte = xcodec.byte_at(values, i)?
      out += [byte != 0]
    } else {
      out += [null]
    }

    i = i + 1
  }

  Ok(out)
}

## Decode a Utf8 column from validity, offsets and data buffers.
export pure decode_utf8_column(validity: Bytes, offsets: Bytes, data: Bytes, length: Int) -> Result[List[Str?], Error] {
  let flags = xcodec.decode_validity_bitmap(validity, length)?
  if offsets.len() < (length + 1) * 4 {
    return Err(error.failure("utf8 offsets buffer too short"))
  }

  var out: List[Str?] = []
  var i = 0
  while i < length {
    if flags[i] {
      let start = xcodec.unpack_int32_le(offsets, i * 4)?
      let end = xcodec.unpack_int32_le(offsets, (i + 1) * 4)?
      if start < 0 or end < start or end > data.len() {
        return Err(error.failure("utf8 offsets out of range"))
      }

      out += [data[start..end].utf8()?]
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
  if header.nodes.len() != fields.len() {
    return Err(error.failure("record batch node count does not match schema"))
  }

  if header.metas.len() < fields.len() * 2 {
    return Err(error.failure("record batch has too few buffers"))
  }

  var columns: List[types.Column] = []
  var cursor = 0
  var i = 0
  while i < fields.len() {
    let field = fields[i]
    let node = header.nodes[i]
    if node.length != header.length {
      return Err(error.failure("record batch node length does not match batch length"))
    }

    if node.null_count < 0 or node.null_count > node.length {
      return Err(error.failure("record batch null count out of range"))
    }

    let validity = extract_buffer(body, header.metas[cursor])?
    cursor = cursor + 1
    match field.kind {
      types.Int32 => {
        let values = extract_buffer(body, header.metas[cursor])?
        cursor = cursor + 1
        columns += [types.I32Col(decode_int_column(validity, values, node.length)?)]
      }
      types.Int64 => {
        let values = extract_buffer(body, header.metas[cursor])?
        cursor = cursor + 1
        columns += [types.I64Col(decode_int64_column(validity, values, node.length)?)]
      }
      types.Float64 => {
        let values = extract_buffer(body, header.metas[cursor])?
        cursor = cursor + 1
        columns += [types.F64Col(decode_float_column(validity, values, node.length)?)]
      }
      types.BoolT => {
        let values = extract_buffer(body, header.metas[cursor])?
        cursor = cursor + 1
        columns += [types.BoolCol(decode_bool_column(validity, values, node.length)?)]
      }
      types.Utf8 => {
        let offsets = extract_buffer(body, header.metas[cursor])?
        cursor = cursor + 1
        let data = extract_buffer(body, header.metas[cursor])?
        cursor = cursor + 1
        columns += [types.Utf8Col(decode_utf8_column(validity, offsets, data, node.length)?)]
      }
    }

    i = i + 1
  }

  if cursor != header.metas.len() {
    return Err(error.failure("record batch buffer count does not match schema"))
  }

  let batch = types.RecordBatch(fields: fields, columns: columns, length: header.length)
  types.validate_batch(batch)?
  Ok(batch)
}

## A decoded IPC stream.
export type DecodedStream = {fields: List[types.Field], batches: List[types.RecordBatch]}

## Read an IPC stream: returns the schema fields and all record batches.
export pure read_stream(data: Bytes) -> Result[DecodedStream, Error] {
  if data.len() < 8 {
    return Err(error.failure("IPC stream is empty"))
  }

  let first = read_framed_message(data, 0)?
  let fields = decode_schema_flatbuffer(first.metadata)?
  var batches: List[types.RecordBatch] = []
  var offset = first.next
  while offset < data.len() {
    let framed = read_framed_message(data, offset)?
    let header_id = fbmod.fb_i16_field(framed.metadata, fbmod.fb_root(framed.metadata)?, 1)?
    if header_id != 3 {
      return Err(error.failure("expected a RecordBatch message in stream"))
    }

    let header = decode_record_batch_header(framed.metadata)?
    batches += [decode_record_batch_message(header, framed.body, fields)?]
    offset = framed.next
  }

  Ok(DecodedStream(fields: fields, batches: batches))
}
