use src.ipc
use src.types

test schema_message_framing {
  let fields = [types.Field("a", types.Int32, true)]
  let msg = ipc.write_schema_message(fields)?
  assert msg.len() > 8
  let cont = bytes.unpack_le(msg[0..4], 4)?
  assert cont == 4294967295
  let meta_len = bytes.unpack_le(msg[4..8], 4)?
  assert meta_len > 0
  assert meta_len <= msg.len()
  assert (meta_len + 7) / 8 * 8 % 8 == 0
}

test schema_roundtrip_preserves_fields {
  let fields = [
    types.Field("i32", types.Int32, true),
    types.Field("i64", types.Int64, false),
    types.Field("f64", types.Float64, true),
    types.Field("flag", types.BoolT, true),
    types.Field("text", types.Utf8, true),
  ]
  let decoded = ipc.read_stream(ipc.write_stream(fields, [])?)?
  assert decoded.fields.len() == 5
  assert decoded.fields[0].name == "i32"
  assert decoded.fields[0].kind == .Int32
  assert decoded.fields[1].kind == .Int64
  assert decoded.fields[1].nullable == false
  assert decoded.fields[2].kind == .Float64
  assert decoded.fields[3].kind == .BoolT
  assert decoded.fields[4].kind == .Utf8
  assert decoded.batches.is_empty()
}

test roundtrip_int32_with_nulls {
  let fields = [types.Field("a", types.Int32, true)]
  let batch = types.RecordBatch(
    fields:,
    columns: [.I32Col([1, null, -3, 2147483647, -2147483648])],
    length: 5,
  )
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  assert decoded.batches.len() == 1
  let values = if let .I32Col(v) = decoded.batches[0].columns[0] { v } else { [] }
  assert values.len() == 5
  assert values[0] == 1
  assert values[1] == null
  assert values[2] == -3
  assert values[3] == 2147483647
  assert values[4] == -2147483648
}

test roundtrip_int64_extremes {
  let fields = [types.Field("a", types.Int64, true)]
  let batch = types.RecordBatch(
    fields:,
    columns: [.I64Col([-9223372036854775807 - 1, 0, 9223372036854775807])],
    length: 3,
  )
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  let values = if let .I64Col(v) = decoded.batches[0].columns[0] { v } else { [] }
  assert values[0] == -9223372036854775807 - 1
  assert values[1] == 0
  assert values[2] == 9223372036854775807
}

test roundtrip_float64_values {
  let fields = [types.Field("a", types.Float64, true)]
  let batch = types.RecordBatch(fields:, columns: [.F64Col([1.5, null, -2.5, 0.1, 1.0 / 0.0])], length: 5)
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  let values = if let .F64Col(v) = decoded.batches[0].columns[0] { v } else { [] }
  assert values[0] == 1.5
  assert values[1] == null
  assert values[2] == -2.5
  assert values[3] == 0.1
  let inf = values[4] ?? 0.0
  assert inf > 1.7976931348623157e308
}

test roundtrip_bool_and_utf8 {
  let fields = [
    types.Field("flag", types.BoolT, true),
    types.Field("text", types.Utf8, true),
  ]
  let batch = types.RecordBatch(
    fields:,
    columns: [.BoolCol([true, false, null]), .Utf8Col(["héllo", "", null])],
    length: 3,
  )
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  let bools = if let .BoolCol(v) = decoded.batches[0].columns[0] { v } else { [] }
  assert bools[0] == true
  assert bools[1] == false
  assert bools[2] == null
  let texts = if let .Utf8Col(v) = decoded.batches[0].columns[1] { v } else { [] }
  assert texts[0] == "héllo"
  assert texts[1] == ""
  assert texts[2] == null
}

test roundtrip_empty_batch {
  let fields = [types.Field("a", types.Int32, true)]
  let batch = types.RecordBatch(fields:, columns: [.I32Col([])], length: 0)
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  assert decoded.batches.len() == 1
  assert decoded.batches[0].length == 0
}

test roundtrip_multiple_batches {
  let fields = [types.Field("a", types.Int32, true)]
  let first = types.RecordBatch(fields:, columns: [.I32Col([1, 2])], length: 2)
  let second = types.RecordBatch(fields:, columns: [.I32Col([3])], length: 1)
  let decoded = ipc.read_stream(ipc.write_stream(fields, [first, second])?)?
  assert decoded.batches.len() == 2
  assert decoded.batches[0].length == 2
  assert decoded.batches[1].length == 1
  let second_values = if let .I32Col(v) = decoded.batches[1].columns[0] { v } else { [] }
  assert second_values[0] == 3
}

test roundtrip_all_null_column {
  let fields = [types.Field("a", types.Int32, true)]
  let batch = types.RecordBatch(fields:, columns: [.I32Col([null, null, null])], length: 3)
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  let values = if let .I32Col(v) = decoded.batches[0].columns[0] { v } else { [] }
  assert values[0] == null
  assert values[1] == null
  assert values[2] == null
}

test read_stream_rejects_bad_continuation {
  let bad = bytes.from_ints([0, 0, 0, 0])?
  let result = ipc.read_stream(bad)
  assert ! (result is Ok(_))
}

test read_stream_rejects_truncated {
  let fields = [types.Field("a", types.Int32, true)]
  let stream_value = ipc.write_stream(fields, [])?
  let truncated = stream_value[0..10]
  let result = ipc.read_stream(truncated)
  assert ! (result is Ok(_))
}

test write_rejects_invalid_batch {
  let fields = [types.Field("a", types.Int32, true)]
  let batch = types.RecordBatch(fields:, columns: [.I32Col([1])], length: 2)
  let result = ipc.write_record_batch_message(batch)
  assert ! (result is Ok(_))
}

test decode_utf8_rejects_invalid_offsets_for_null_values {
  let validity = bytes.from_ints([0])?
  let offsets = bytes.from_ints([0, 0, 0, 0, 2, 0, 0, 0])?
  let data = bytes.from_ints([65])?
  assert ! (ipc.decode_utf8_column(validity, offsets, data, 1) is Ok(_))
}
