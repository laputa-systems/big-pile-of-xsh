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
    ["int width 24"]: "unsupported integer bit width",
    ["int16 values one byte short"]: "int16 values buffer too short",
    ["time32 in microseconds"]: "time unit does not fit its bit width",
    ["time64 of 32 bits"]: "time unit does not fit its bit width",
    ["time of a whole day"]: "time value is outside a day",
    ["negative time"]: "time value is outside a day",
    ["date64 within a day"]: "date64 value is not a whole number of days",
    ["duration unit 4"]: "invalid duration unit",
    ["binary offsets go backwards"]: "binary offsets out of range",
    ["binary offset past the data"]: "binary offsets out of range",
    ["binary first offset negative"]: "binary first offset out of range",
    ["binary offsets one entry short"]: "binary offsets buffer too short",
    ["binary null count 0"]: "record batch null count does not match validity bitmap",
    ["fixed-size binary width 0"]: "fixed-size binary width must be at least 1",
    ["fixed-size binary width -1"]: "fixed-size binary width must be at least 1",
    ["fixed-size binary width past the values"]: "fixed-size binary values buffer too short",
    ["list offsets go backwards"]: "list offsets out of range",
    ["list offset past the child"]: "list offsets out of range",
    ["list first offset negative"]: "list first offset out of range",
    ["list offsets one entry short"]: "list offsets buffer too short",
    ["list null count 0"]: "record batch null count does not match validity bitmap",
    ["list child longer than its values"]: "invalid node length",
    ["list child length past the body"]: "invalid node length",
    ["list child length negative"]: "record batch null count out of range",
    ["list without a child"]: "list field needs exactly one child field",
    ["list with two children"]: "list field needs exactly one child field",
    ["int with a child"]: "a field of this type cannot have child fields",
    ["struct child shorter than the struct"]: "struct child length does not match the struct",
    ["struct null count 0"]: "record batch null count does not match validity bitmap",
    ["struct bitmap cut off"]: "validity bitmap is truncated",
    ["struct without fields"]: "struct without fields is unsupported",
    ["dictionary index past its end"]: "dictionary index out of range",
    ["dictionary index negative"]: "dictionary index out of range",
    ["dictionary message missing"]: "record batch uses a dictionary that has not been read",
    ["dictionary under another id"]: "dictionary id is not in the schema",
    ["dictionary delta comes first"]: "dictionary delta without a dictionary",
    ["dictionary of int64"]: "only utf8 dictionaries are supported",
    ["33 lists"]: "fields are nested too deeply",
    ["60 lists"]: "fields are nested too deeply",
    ["null type"]: "unsupported type id in schema",
    ["float16"]: "unsupported floating-point precision",
    ["decimal"]: "unsupported type id in schema",
    ["month interval"]: "unsupported type id in schema",
    ["large string"]: "unsupported type id in schema",
    ["large binary"]: "unsupported type id in schema",
    ["string view"]: "unsupported type id in schema",
    ["large list"]: "unsupported type id in schema",
    ["fixed-size list"]: "unsupported type id in schema",
    ["map"]: "unsupported type id in schema",
    ["union"]: "unsupported type id in schema",
    ["run-end encoded"]: "unsupported type id in schema",
    ["large string in a list"]: "unsupported type id in schema",
    ["lz4 body"]: "compressed record batches are unsupported",
    ["metadata length no multiple of 8"]: "IPC metadata length is not a multiple of 8",
    ["custom metadata without a key"]: "custom metadata entry has no key or no value",
    ["custom metadata without a value"]: "custom metadata entry has no key or no value",
    ["int8 index -1 of 256 strings"]: "dictionary index out of range",
    ["rows without columns"]: "empty batch must have length 0",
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
