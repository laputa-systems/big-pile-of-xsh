use src.ipc
use src.types

type Part = {offset: Int, count: Int}

pure temporal_fields() -> List[types.Field] {
  [
    types.Field("day", .Date32, true),
    types.Field("s", .Timestamp(.Second, null), true),
    types.Field("ms_utc", .Timestamp(.Millisecond, "UTC"), true),
    types.Field("us_named", .Timestamp(.Microsecond, "America/New_York"), true),
    types.Field("ns_offset", .Timestamp(.Nanosecond, "+05:30"), true),
    types.Field("ns", .Timestamp(.Nanosecond, null), true),
  ]
}

pure temporal_source() -> types.RecordBatch {
  let days: List[Int?] = [0, null, -1, 19000, -2147483648, 2147483647, null, null, null, 1, 2, null]
  let least = -9223372036854775807 - 1
  let ticks: List[Int?] = [0, -1, null, 9223372036854775807, least, 1700000000123456789, null, null, null, 5, null, 7]
  types.RecordBatch(
    fields: temporal_fields(),
    columns: [.Date32Col(days), @[.TimestampCol(ticks) for _ in range(5)]],
    length: 12,
  )
}

pure one(kind: types.TypeId, column: types.Column) -> Result[Bytes, Error] {
  let fields = [types.Field("a", kind, true)]
  ipc.write_stream(fields, [types.RecordBatch(fields:, columns: [column], length: types.column_length(column))])
}

test pyarrow_temporal_batches { |ctx|
  let data = (ctx.core_dir / p"fixtures/pyarrow-temporal.stream").read_bytes()?
  let decoded = ipc.read_stream(data)?
  let source = temporal_source()
  let parts = [
    Part(offset: 0, count: 12),
    Part(offset: 0, count: 0),
    Part(offset: 1, count: 10),
    Part(offset: 6, count: 3),
    Part(offset: 9, count: 3),
    Part(offset: 11, count: 1),
  ]
  assert decoded.fields == temporal_fields()
  assert decoded.batches == [types.slice_batch(source, part.offset, part.count)? for part in parts]
  let rewritten = ipc.read_stream(ipc.write_stream(decoded.fields, decoded.batches)?)?
  assert rewritten == decoded
}

# Every stream comes from PyArrow, most with one metadata value changed by
# fixtures/interop.py. The second column says whether PyArrow itself rejects it.
test rejects_malformed_and_unsupported_streams { |ctx|
  let expected: Map[Str] = {
    ["timestamp unit 4"]: "invalid timestamp unit",
    ["timestamp unit -1"]: "invalid timestamp unit",
    ["timestamp unit outside its table"]: "flatbuffer field offset out of table",
    ["timestamp type table absent"]: "field type table is missing",
    ["zone longer than the metadata"]: "flatbuffer string overruns buffer",
    ["zone is not UTF-8"]: "byte data is not valid UTF-8 at byte 0",
    ["zone offset 0"]: "flatbuffer offset points into itself",
    ["zone without its zero byte"]: "flatbuffer string has no zero byte after it",
    ["field name offset 0"]: "flatbuffer offset points into itself",
    ["field name without its zero byte"]: "flatbuffer string has no zero byte after it",
    ["fields offset 0"]: "flatbuffer offset points into itself",
    ["big-endian schema"]: "big-endian streams are unsupported",
    ["timestamp values one byte short"]: "int64 values buffer too short",
    ["timestamp null count 0"]: "record batch null count does not match validity bitmap",
    ["date unit 2"]: "invalid date unit",
    ["date unit -1"]: "invalid date unit",
    ["date values one byte short"]: "int32 values buffer too short",
    ["batch metadata version 0"]: "unsupported metadata version",
    ["batch metadata version 2"]: "unsupported metadata version",
    ["batch metadata version 5"]: "unsupported metadata version",
    ["batch metadata version 99"]: "unsupported metadata version",
    ["V4 metadata"]: "unsupported metadata version",
    ["legacy framing"]: "invalid IPC continuation marker",
    ["legacy end marker"]: "truncated IPC message header",
    date64: "date64 is unsupported",
    time32: "unsupported type id in schema",
    duration: "unsupported type id in schema",
    uint32: "unsigned integers are unsupported",
    uint64: "unsigned integers are unsupported",
    float32: "unsupported floating-point precision",
    ["empty float32"]: "unsupported floating-point precision",
    list: "nested fields are unsupported",
    dictionary: "dictionary-encoded fields are unsupported",
    ["lz4 body"]: "compressed record batches are unsupported",
  }
  let lines = (ctx.core_dir / p"fixtures/rejected.tsv").read_text()?.trim().split("\n")
  let actual: Map[Str] = {
    [line.split("\t")[0]]: match ipc.read_stream(line.split("\t")[2].base64_decode()?) {
      Ok(_) => "accepted",
      Err(failure) => failure.message,
    }
    for line in lines
  }
  assert actual == expected
}

test writer_rejects_values_the_type_cannot_hold {
  assert one(.Date32, .Date32Col([2147483647, -2147483648])) is Ok(_)
  assert one(.Date32, .Date32Col([2147483648])) is Err(_)
  assert one(.Date32, .Date32Col([-2147483649])) is Err(_)
  assert one(.Timestamp(.Second, ""), .TimestampCol([1])) is Err(_)
  assert one(.Timestamp(.Second, null), .I64Col([1])) is Err(_)
  assert one(.Date32, .I32Col([1])) is Err(_)
}

test writer_rejects_a_batch_with_another_schema {
  let stream_fields = [types.Field("a", .Timestamp(.Second, null), true)]
  let batch_fields = [types.Field("a", .Timestamp(.Millisecond, null), true)]
  let batch = types.RecordBatch(fields: batch_fields, columns: [.TimestampCol([1])], length: 1)
  assert ipc.write_stream(batch_fields, [batch]) is Ok(_)
  assert ipc.write_stream(stream_fields, [batch]) is Err(_)
}
