use fixtures.text
use src.aggregate
use src.fb as fbmod
use src.file
use src.ipc
use src.types

# One batch of one column.
pure one(kind: types.TypeId, column: types.Column) -> Result[Bytes, Error] {
  let fields = [types.Field("a", kind, true)]
  ipc.write_stream(fields, [types.RecordBatch(fields:, columns: [column], length: types.column_length(column))])
}

pure failure_of(result: Result[Bytes, Error]) -> Str {
  match result {
    Ok(_) => "accepted"
    Err(problem) => problem.message
  }
}

# fixtures/interop.py wrote both the streams and files and the text of their values, as PyArrow
# reads them.
test values_match_pyarrow { |ctx|
  let lines = (ctx.core_dir / p"fixtures/values.tsv").read_text()?.trim().split("\n")
  assert lines.len() == 12
  for line in lines {
    let parts = line.split("\t")
    let decoded = text.read(parts[2].base64_decode()?)?
    assert text.describe(decoded)? == parts[1]

    let fields = [types.plain_field(field) for field in decoded.fields]
    let batches = [types.plain_batch(batch)? for batch in decoded.batches]
    let rewritten = ipc.read_stream(ipc.write_stream(fields, batches)?)?
    let archive = file.read_file(file.write_file(fields, batches)?)?
    assert rewritten.fields == fields
    assert archive.fields == fields
    assert text.describe(rewritten)? == parts[1]
    assert text.describe(archive)? == parts[1]
  }
}

# PyArrow wrote the last row with unsigned indices up to 255 and the ordered flag set.
test dictionary_encoding_parameters { |ctx|
  let lines = (ctx.core_dir / p"fixtures/values.tsv").read_text()?.trim().split("\n")
  let decoded = text.read(lines[-1].split("\t")[2].base64_decode()?)?
  assert decoded.fields[0].kind == .DictUtf8(types.DictEncoding(0, .UInt8, true))
  let column = decoded.batches[0].columns[0]
  let indices: List[Int?] = if let .DictCol(data) = column { data.indices } else { [] }
  let expected: List[Int?] = [255, null, 128, 127, 0]
  assert indices == expected

  # The same writer leaves the flag out when it is false.
  let plain = [line for line in lines if line.starts_with("dictionary replaced\t")][0]
  let kind = text.read(plain.split("\t")[2].base64_decode()?)?.fields[0].kind
  assert kind == .DictUtf8(types.DictEncoding(0, .Int32, false))
}

# Read a batch of plain integers as indices into a dictionary of COUNT strings.
pure as_indices(plain: types.TypeId, column: types.Column, count: Int) -> Result[List[Int?], Error] {
  let fields = [types.Field("a", plain, true)]
  let batch = types.RecordBatch(fields:, columns: [column], length: types.column_length(column))
  let framed = ipc.read_framed_message(ipc.write_record_batch_message(batch)?, 0)?
  let coded = [types.Field("a", .DictUtf8(types.DictEncoding(7, plain, false)), true)]
  let strings: List[Str?] = ["" for _ in range(count)]
  let header = ipc.decode_record_batch_header(framed.metadata)?
  let decoded = ipc.decode_record_batch_message(header, framed.body, coded, {[7]: strings})?
  if let .DictCol(data) = decoded.columns[0] { Ok(data.indices) } else { Ok([]) }
}

# The dictionaries hold every index of the width, so a wrong sign would give a valid index.
test dictionary_index_sign_follows_its_type {
  let small: List[Int?] = [0, 127, 128, 255]
  let large: List[Int?] = [0, 32767, 32768, 65535]
  assert as_indices(.UInt8, .U8Col(small), 256)? == small
  assert as_indices(.UInt16, .U16Col(large), 65536)? == large
  assert as_indices(.Int8, .I8Col([127]), 256)?[0] == 127
  assert as_indices(.Int16, .I16Col([32767]), 65536)?[0] == 32767
  assert as_indices(.Int8, .I8Col([-1]), 256) is Err(_)
  assert as_indices(.Int16, .I16Col([-1]), 65536) is Err(_)
  assert as_indices(.Int32, .I32Col([-1]), 256) is Err(_)
  assert as_indices(.Int64, .I64Col([-1]), 256) is Err(_)
}

test uint64_words {
  assert types.uint64_text(9223372036854775807) == "9223372036854775807"
  assert types.uint64_text(-9223372036854775807 - 1) == "9223372036854775808"
  assert types.uint64_text(-9223372036854775807) == "9223372036854775809"
  assert types.uint64_text(-7) == "18446744073709551609"
  assert types.uint64_text(-1) == "18446744073709551615"
  assert types.uint64_int(5)? == 5
  assert types.uint64_int(-1) is Err(_)
}

test writer_rejects_values_outside_the_type {
  let expected = "integer does not fit its column"
  assert failure_of(one(.Int8, .I8Col([-129]))) == expected
  assert failure_of(one(.Int8, .I8Col([128]))) == expected
  assert failure_of(one(.UInt8, .U8Col([-1]))) == expected
  assert failure_of(one(.UInt8, .U8Col([256]))) == expected
  assert failure_of(one(.Int16, .I16Col([32768]))) == expected
  assert failure_of(one(.UInt16, .U16Col([65536]))) == expected
  assert one(.UInt32, .U32Col([4294967296])) is Err(_)
  assert one(.UInt32, .U32Col([-1])) is Err(_)
  assert failure_of(one(.Float32, .F32Col([1.0e39]))) == "value does not fit float32"
  assert one(.Float32, .F32Col([1.0 / 0.0, -1.0 / 0.0, 0.0 / 0.0])) is Ok(_)
  assert failure_of(one(.Time32(.Second), .TimeCol([86400]))) == "time value is outside a day"
  assert failure_of(one(.Time32(.Microsecond), .TimeCol([1]))) == "invalid time unit"
  assert failure_of(one(.Time64(.Second), .TimeCol([1]))) == "invalid time unit"
  assert failure_of(one(.Date64, .Date64Col([1]))) == "date64 value is not a whole number of days"
  assert failure_of(one(.FixedBinary(2), .BinaryCol([b"a"]))) == "fixed-size binary value has another width"
  assert failure_of(one(.FixedBinary(0), .BinaryCol([]))) == "fixed-size binary width must be at least 1"
}

test writer_rejects_malformed_nested_columns {
  let item = types.Field("item", .Int32, true)
  let values: types.Column = .I32Col([1, 2])
  let backwards = types.ListData(valid: [true, true], offsets: [0, 2, 1], values:)
  let past = types.ListData(valid: [true], offsets: [0, 3], values:)
  let short = types.ListData(valid: [true, true], offsets: [0, 1], values:)
  let other = types.ListData(valid: [true], offsets: [0, 1], values: .I64Col([1]))
  assert failure_of(one(.ListOf(item), .ListCol(backwards))) == "list offsets out of range"
  assert failure_of(one(.ListOf(item), .ListCol(past))) == "list offsets out of range"
  assert failure_of(one(.ListOf(item), .ListCol(short))) == "list offset count does not match the list count"
  assert failure_of(one(.ListOf(item), .ListCol(other))) == "column kind does not match field kind"

  let uneven = types.StructData(valid: [true], children: [values])
  assert failure_of(one(.StructOf([item]), .StructCol(uneven))) == "struct child length does not match the struct"
  assert failure_of(one(.StructOf([]), .StructCol(types.StructData(valid: [], children: [])))) == "struct without fields is unsupported"

  let coded = types.DictData(indices: [0], dictionary: ["a"])
  let encoding = types.DictEncoding(0, .Int32, false)
  assert failure_of(one(.DictUtf8(encoding), .DictCol(coded))) == "writing dictionary-encoded columns is unsupported"
}

# Lists around an int32 column, one value in each.
pure nested(depth: Int) -> Result[Bytes, Error] {
  var kind: types.TypeId = .Int32
  var column: types.Column = .I32Col([1])
  for _ in range(depth) {
    kind = .ListOf(types.Field("item", kind, true))
    column = .ListCol(types.ListData(valid: [true], offsets: [0, 1], values: column))
  }

  one(kind, column)
}

test nesting_depth_is_bounded {
  let deepest = nested(types.MAX_DEPTH - 1)?
  assert ipc.read_stream(deepest)?.batches.len() == 1
  assert failure_of(nested(types.MAX_DEPTH)) == "fields are nested too deeply"
}

# Each struct below names its only child twice, so 24 tables describe 2^24 fields.
test shared_field_tables_are_bounded {
  var kind: types.TypeId = .Int32
  let extra = types.Field("y", .Int32, true)
  for _ in range(24) { kind = .StructOf([types.Field("x", kind, true), extra]) }
  let metadata = ipc.build_schema_flatbuffer([types.Field("a", kind, true)])?
  let honest = ipc.decode_schema_flatbuffer(metadata)?
  assert honest[0].kind == kind

  var data = [byte for byte in metadata]
  let schema = fbmod.fb_uoffset_field(metadata, fbmod.fb_root(metadata)?, 2)? ?? 0
  var vector = fbmod.fb_uoffset_field(metadata, schema, 1)? ?? 0
  for _ in range(24) {
    let field = fbmod.fb_resolve(metadata, vector + 4)?
    vector = fbmod.fb_uoffset_field(metadata, field, 5)? ?? 0
    let shared = fbmod.fb_read_u32(metadata, vector + 4)? - 4
    for i in range(4) { data[vector + 8 + i] = bytes.pack_le(shared, 4)?.byte_at(i) ?? 0 }
  }

  let message = match ipc.decode_schema_flatbuffer(bytes.from_ints(data)?) {
    Ok(_) => "accepted",
    Err(problem) => problem.message,
  }
  assert message == "schema has more fields or text than its size allows"
}

# A schema of COUNT fields that all point to the name of the last one.
pure one_name(count: Int, name: Str) -> Result[Bytes, Error] {
  let fields = [types.Field(if i == count - 1 { name } else { "" }, .Int32, true) for i in range(count)]
  let metadata = ipc.build_schema_flatbuffer(fields)?
  let schema = fbmod.fb_uoffset_field(metadata, fbmod.fb_root(metadata)?, 2)? ?? 0
  let vector = fbmod.fb_uoffset_field(metadata, schema, 1)? ?? 0
  let last = fbmod.fb_resolve(metadata, vector + 4 * count)?
  let target = fbmod.fb_uoffset_field(metadata, last, 0)? ?? 0
  var data = [byte for byte in metadata]
  for i in range(count) {
    let slot = fbmod.fb_table_field(metadata, fbmod.fb_resolve(metadata, vector + 4 + 4 * i)?, 0)? ?? 0
    let offset = bytes.pack_le(target - slot, 4)?
    for j in range(4) { data[slot + j] = offset.byte_at(j) ?? 0 }
  }

  bytes.from_ints(data)
}

# Fields may share a name, but the copies may not grow far beyond the schema.
test shared_names_are_bounded {
  let name = "timestamp_of_the_last_change"
  assert [field.name for field in ipc.decode_schema_flatbuffer(one_name(100, name)?)?] == [name for _ in range(100)]

  let long = "n".repeat(4000)?
  assert ipc.decode_schema_flatbuffer(one_name(1, long)?)?[0].name == long
  let message = match ipc.decode_schema_flatbuffer(one_name(100, long)?) {
    Ok(_) => "accepted",
    Err(problem) => problem.message,
  }
  assert message == "schema has more fields or text than its size allows"
}

test slices_of_nested_columns {
  let item = types.Field("item", .Utf8, true)
  let lists = types.ListData(
    valid: [true, false, true],
    offsets: [1, 3, 3, 4],
    values: .Utf8Col(["-", "a", null, "b", "-"]),
  )
  let fields = [
    types.Field("l", .ListOf(item), true),
    types.Field("s", .StructOf([types.Field("l", .ListOf(item), true)]), true),
  ]
  let structs = types.StructData(valid: [false, true, true], children: [.ListCol(lists)])
  let batch = types.RecordBatch(fields:, columns: [.ListCol(lists), .StructCol(structs)], length: 3)
  let part = types.slice_batch(batch, 1, 2)?
  let written = ipc.read_stream(ipc.write_stream(fields, [part])?)?

  # The written list keeps only the value its offsets span.
  assert written.batches[0].columns[0] == .ListCol(
    types.ListData(valid: [false, true], offsets: [0, 0, 1], values: .Utf8Col(["b"])),
  )
  assert text.describe(written)? == "6c=null [s62];73={null} {[s62]};."
  assert types.slice_column(.ListCol(lists), 2, 2) is Err(_)
}

pure file_error(data: Bytes) -> Str {
  match file.read_file(data) {
    Ok(_) => "accepted"
    Err(problem) => problem.message
  }
}

# DATA with the 64-bit word at one position replaced.
pure with_word(data: Bytes, at: Int, word: Int) -> Result[Bytes, Error] {
  Ok(bytes.concat([data[..at], bytes.pack_signed(word, 8, "little")?, data[at + 8..]]))
}

test file_rejects_damage {
  let fields = [types.Field("a", .Int32, true)]
  let batch = types.RecordBatch(fields:, columns: [.I32Col([1, null])], length: 2)
  let data = file.write_file(fields, [batch, batch])?
  assert file.read_file(data)?.batches == [batch, batch]
  assert file.read_file(file.write_file(fields, [])?)?.batches.is_empty()

  let end = data.len() - 10
  let footer = end - bytes.unpack_le(data, 4, offset: end)?
  assert file_error(data[..data.len() - 1]) == "not an Arrow IPC file"
  assert file_error(data[1..]) == "not an Arrow IPC file"
  assert file_error(b"ARROW1") == "not an Arrow IPC file"
  assert file_error(bytes.concat([data[..end], bytes.pack_le(data.len(), 4)?, data[end + 4..]])) == "file footer length out of range"

  # The two blocks are the last 48 bytes of the footer: offset, metadata size, body size.
  let blocks = end - 48
  assert blocks > footer
  let first = data[blocks..blocks + 24]
  let shared = bytes.concat([data[..blocks], first, first, data[end..]])
  assert file.read_file(shared)?.batches == [batch, batch]
  assert file_error(with_word(data, blocks, 4)?) == "file block offset out of range"
  assert file_error(with_word(data, blocks, 1000000)?) == "file block offset out of range"
  assert file_error(with_word(data, blocks + 8, 0)?) == "file block size out of range"
  assert file_error(with_word(data, blocks + 16, -8)?) == "file block size out of range"
  assert file_error(with_word(data, blocks + 16, 8)?) == "file block does not match its message"
  assert file_error(with_word(data, blocks + 16, 1000000)?) == "file blocks overlap"
}

# One block is always shorter than the file, so only their sum shows that they share a message.
test file_blocks_may_not_repeat_a_message {
  let fields = [types.Field("a", .Int64, true)]
  let large = types.RecordBatch(fields:, columns: [.I64Col([i for i in range(200)])], length: 200)
  let small = types.RecordBatch(fields:, columns: [.I64Col([1])], length: 1)
  let data = file.write_file(fields, [large, small])?
  assert file.read_file(data)?.batches == [large, small]

  let end = data.len() - 10
  let first = data[end - 48..end - 24]
  assert file_error(bytes.concat([data[..end - 48], first, first, data[end..]])) == "file blocks overlap"
}

test file_rejects_an_unpadded_metadata_length {
  let fields = [types.Field("a", .Int64, true)]
  let batch = types.RecordBatch(fields:, columns: [.I64Col([1, 2, 3, 4])], length: 4)
  let data = file.write_file(fields, [batch])?
  let start = 8 + ipc.write_schema_message(fields)?.len()
  let size = bytes.unpack_le(data, 4, offset: start + 4)?
  let body = start + 8 + size

  # Four more bytes of metadata, with the block as long as the padded length says.
  let longer = bytes.concat(
    [
      data[..start + 4],
      bytes.pack_le(size + 4, 4)?,
      data[start + 8..body],
      bytes.zero(8)?,
      data[body..],
    ],
  )
  let block = longer.len() - 10 - 24
  assert file_error(with_word(longer, block + 8, size + 16)?) == "IPC metadata length is not a multiple of 8"
}

test groups_by_a_string_column {
  let fields = [types.Field("k", .Utf8, true), types.Field("v", .Int64, true)]
  let first = types.RecordBatch(fields:, columns: [.Utf8Col(["a", null, "a"]), .I64Col([1, 2, null])], length: 3)
  let second = types.RecordBatch(fields:, columns: [.Utf8Col(["b", "a", null]), .I64Col([null, 4, -9])], length: 3)
  let totals = aggregate.totals_by_key([first, second], 0, 1)?
  let keys: List[Str?] = ["a", null, "b"]
  assert totals.keys == keys
  assert totals.rows == [3, 2, 1]
  assert totals.nulls == [1, 0, 1]
  assert totals.sums == [5, -7, 0]
  assert aggregate.totals_by_key([first], 1, 1) is Err(_)
  assert aggregate.totals_by_key([first], 0, 0) is Err(_)
}
