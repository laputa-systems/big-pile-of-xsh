##! Arrow IPC file writer and reader: a stream between magic bytes, with a footer that
##! holds the schema and says where each message starts.
use src.codec as xcodec
use src.fb as fbmod
use src.ipc
use src.types

const MAGIC = b"ARROW1"

# One Block of the footer: where a message starts and the size of its two parts.
type Block = {offset: Int, metadata: Int, body: Int}

# The footer names no dictionaries, because the writer never makes any.
pure build_footer(fields: List[types.Field], blocks: List[Block]) -> Result[Bytes, Error] {
  var b = fbmod.fb_reserve_root(fbmod.fb_new())
  let table = b.buf.len()
  b = fbmod.fb_i32(b, 0)
  b = fbmod.fb_align(fbmod.fb_i16(b, ipc.METADATA_VERSION), 4)
  let schema_slot = fbmod.fb_placeholder(b)
  let batches_slot = fbmod.fb_placeholder(schema_slot.builder)
  let vtable = fbmod.fb_write_vtable(batches_slot.builder, 16, [4, 8, 0, 12])
  b = fbmod.fb_set_soff(vtable.builder, table, vtable.pos)
  b = ipc.build_schema_at(fbmod.fb_patch(b, 0, table), schema_slot.pos, fields)?

  # The blocks are aligned to 8 bytes, so their count stands 4 bytes before such a position.
  b = fbmod.fb_u32(fbmod.fb_align(b, 8), 0)
  b = fbmod.fb_patch(b, batches_slot.pos, b.buf.len())
  b = fbmod.fb_u32(b, blocks.len())
  for block in blocks {
    b = fbmod.fb_i64(b, block.offset)
    b = fbmod.fb_i64(b, block.metadata)
    b = fbmod.fb_i64(b, block.body)
  }

  fbmod.fb_finish(b)
}

## Write a full IPC file with the given batches.
export pure write_file(fields: List[types.Field], batches: List[types.RecordBatch]) -> Result[Bytes, Error] {
  let schema = ipc.write_schema_message(fields)?
  var parts = [MAGIC, bytes.zero(2)?, schema]
  var offset = 8 + schema.len()
  var blocks: List[Block] = []
  for batch in batches {
    return Err(error.failure("batch fields do not match the file schema")) when batch.fields != fields

    let message = ipc.write_record_batch_message(batch)?
    let body = ipc.read_framed_message(message, 0)?.body.len()
    parts += [message]
    blocks += [Block(offset:, metadata: message.len() - body, body:)]
    offset += message.len()
  }

  let footer = build_footer(fields, blocks)?
  let end = bytes.concat([xcodec.pack_u32_le(4294967295)?, bytes.zero(4)?])
  Ok(bytes.concat([@parts, end, footer, xcodec.pack_u32_le(footer.len())?, MAGIC]))
}

pure read_blocks(footer: Bytes, table: Int, field_id: Int) -> Result[List[Block], Error] {
  let vector = fbmod.fb_uoffset_field(footer, table, field_id)?
  return Ok([]) when vector == null

  let blocks: List[Block] = collect {
    for i in range(fbmod.fb_vector_len(footer, vector)?) {
      let at = fbmod.fb_vector_elem(vector, i, 24)
      yield Block(
        offset: fbmod.fb_read_i64(footer, at)?,
        metadata: fbmod.fb_read_i32(footer, at + 8)?,
        body: fbmod.fb_read_i64(footer, at + 16)?,
      )
    }
  }

  Ok(blocks)
}

# Read the message a block points to and check that it is as long as the block says.
pure read_block(messages: Bytes, block: Block) -> Result[ipc.FramedMessage, Error] {
  if block.offset < 8 or block.offset % 8 != 0 or block.offset > messages.len() {
    return Err(error.failure("file block offset out of range"))
  }

  let framed = ipc.read_framed_message(messages, block.offset)?
  if framed.body.len() != block.body or framed.next - block.offset - framed.body.len() != block.metadata {
    return Err(error.failure("file block does not match its message"))
  }

  Ok(framed)
}

## Read an IPC file: returns the schema fields and all record batches. The footer decides
## which messages belong to the file and in which order.
export pure read_file(data: Bytes) -> Result[ipc.DecodedStream, Error] {
  if data.len() < 24 or data[..6] != MAGIC or data[data.len() - 6..] != MAGIC {
    return Err(error.failure("not an Arrow IPC file"))
  }

  let footer_length = xcodec.unpack_u32_le(data, data.len() - 10)?
  return Err(error.failure("file footer length out of range")) when footer_length < 4 or footer_length > data.len() - 18

  let messages = data[..data.len() - 10 - footer_length]
  let footer = data[messages.len()..data.len() - 10]
  let table = fbmod.fb_root(footer)?
  return Err(error.failure("unsupported metadata version")) when fbmod.fb_i16_field(footer, table, 0)? != ipc.METADATA_VERSION

  let _ = ipc.check_custom_metadata(footer, table, 4)?
  let schema = fbmod.fb_uoffset_field(footer, table, 1)?
  return Err(error.failure("schema table is missing")) when schema == null
  let fields = ipc.decode_schema_table(footer, schema)?
  let dictionary_blocks = read_blocks(footer, table, 2)?
  let batch_blocks = read_blocks(footer, table, 3)?

  # Blocks that share a message would let a small file grow into any number of rows.
  var total = 0
  for block in [@dictionary_blocks, @batch_blocks] {
    return Err(error.failure("file block size out of range")) when block.metadata < 8 or block.body < 0
    return Err(error.failure("file blocks overlap")) when block.body > messages.len() - total - block.metadata
    total += block.metadata + block.body
  }

  var dictionaries: Map[Int, List[Str?]] = {}
  for block in dictionary_blocks {
    let framed = read_block(messages, block)?
    return Err(error.failure("expected a DictionaryBatch message in file")) when ipc.message_kind(framed)? != 2
    let next = ipc.decode_dictionary_message(framed.metadata, framed.body, fields)?
    return Err(error.failure("file replaces a dictionary")) when ! next.delta and next.id in dictionaries
    dictionaries = ipc.add_dictionary(dictionaries, next)?
  }

  let batches: List[types.RecordBatch] = collect {
    for block in batch_blocks {
      let framed = read_block(messages, block)?
      let header = ipc.decode_record_batch_header(framed.metadata)?
      yield ipc.decode_record_batch_message(header, framed.body, fields, dictionaries)?
    }
  }

  Ok(ipc.DecodedStream(fields:, batches:))
}
