use src.ipc
use src.types

test schema_message_framing {
  let fields = [types.Field(name: "a", kind: types.Int32, nullable: true)]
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
    types.Field(name: "i32", kind: types.Int32, nullable: true),
    types.Field(name: "i64", kind: types.Int64, nullable: false),
    types.Field(name: "f64", kind: types.Float64, nullable: true),
    types.Field(name: "flag", kind: types.BoolT, nullable: true),
    types.Field(name: "text", kind: types.Utf8, nullable: true),
  ]
  let decoded = ipc.read_stream(ipc.write_stream(fields, [])?)?
  assert decoded.fields.len() == 5
  assert decoded.fields[0].name == "i32"
  assert decoded.fields[0].kind == types.Int32
  assert decoded.fields[1].kind == types.Int64
  assert decoded.fields[1].nullable == false
  assert decoded.fields[2].kind == types.Float64
  assert decoded.fields[3].kind == types.BoolT
  assert decoded.fields[4].kind == types.Utf8
  assert decoded.batches.len() == 0
}

test roundtrip_int32_with_nulls {
  let fields = [types.Field(name: "a", kind: types.Int32, nullable: true)]
  let batch = types.RecordBatch(
    fields: fields,
    columns: [types.I32Col([1, null, -3, 2147483647, -2147483648])],
    length: 5,
  )
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  assert decoded.batches.len() == 1
  let values = match decoded.batches[0].columns[0] {
    types.I32Col(v) => v,
    else => [],
  }
  assert values.len() == 5
  assert values[0] == 1
  assert values[1] == null
  assert values[2] == -3
  assert values[3] == 2147483647
  assert values[4] == -2147483648
}

test roundtrip_int64_extremes {
  let fields = [types.Field(name: "a", kind: types.Int64, nullable: true)]
  let batch = types.RecordBatch(
    fields: fields,
    columns: [types.I64Col([-9223372036854775807 - 1, 0, 9223372036854775807])],
    length: 3,
  )
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  let values = match decoded.batches[0].columns[0] {
    types.I64Col(v) => v,
    else => [],
  }
  assert values[0] == -9223372036854775807 - 1
  assert values[1] == 0
  assert values[2] == 9223372036854775807
}

test roundtrip_float64_values {
  let fields = [types.Field(name: "a", kind: types.Float64, nullable: true)]
  let batch = types.RecordBatch(fields: fields, columns: [types.F64Col([1.5, null, -2.5, 0.1, 1.0 / 0.0])], length: 5)
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  let values = match decoded.batches[0].columns[0] {
    types.F64Col(v) => v,
    else => [],
  }
  assert values[0] == 1.5
  assert values[1] == null
  assert values[2] == -2.5
  assert values[3] == 0.1
  let inf = values[4] ?? 0.0
  assert inf > 1.7976931348623157e308
}

test roundtrip_bool_and_utf8 {
  let fields = [
    types.Field(name: "flag", kind: types.BoolT, nullable: true),
    types.Field(name: "text", kind: types.Utf8, nullable: true),
  ]
  let batch = types.RecordBatch(
    fields: fields,
    columns: [types.BoolCol([true, false, null]), types.Utf8Col(["héllo", "", null])],
    length: 3,
  )
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  let bools = match decoded.batches[0].columns[0] {
    types.BoolCol(v) => v,
    else => [],
  }
  assert bools[0] == true
  assert bools[1] == false
  assert bools[2] == null
  let texts = match decoded.batches[0].columns[1] {
    types.Utf8Col(v) => v,
    else => [],
  }
  assert texts[0] == "héllo"
  assert texts[1] == ""
  assert texts[2] == null
}

test roundtrip_empty_batch {
  let fields = [types.Field(name: "a", kind: types.Int32, nullable: true)]
  let batch = types.RecordBatch(fields: fields, columns: [types.I32Col([])], length: 0)
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  assert decoded.batches.len() == 1
  assert decoded.batches[0].length == 0
}

test roundtrip_multiple_batches {
  let fields = [types.Field(name: "a", kind: types.Int32, nullable: true)]
  let first = types.RecordBatch(fields: fields, columns: [types.I32Col([1, 2])], length: 2)
  let second = types.RecordBatch(fields: fields, columns: [types.I32Col([3])], length: 1)
  let decoded = ipc.read_stream(ipc.write_stream(fields, [first, second])?)?
  assert decoded.batches.len() == 2
  assert decoded.batches[0].length == 2
  assert decoded.batches[1].length == 1
  let second_values = match decoded.batches[1].columns[0] {
    types.I32Col(v) => v,
    else => [],
  }
  assert second_values[0] == 3
}

test roundtrip_all_null_column {
  let fields = [types.Field(name: "a", kind: types.Int32, nullable: true)]
  let batch = types.RecordBatch(fields: fields, columns: [types.I32Col([null, null, null])], length: 3)
  let decoded = ipc.read_stream(ipc.write_stream(fields, [batch])?)?
  let values = match decoded.batches[0].columns[0] {
    types.I32Col(v) => v,
    else => [],
  }
  assert values[0] == null
  assert values[1] == null
  assert values[2] == null
}

test read_stream_rejects_bad_continuation {
  let bad = bytes.from_ints([0, 0, 0, 0])?
  let result = ipc.read_stream(bad)
  assert match result { Ok(_) => false, Err(_) => true }
}

test read_stream_rejects_truncated {
  let fields = [types.Field(name: "a", kind: types.Int32, nullable: true)]
  let stream_value = ipc.write_stream(fields, [])?
  let truncated = stream_value[0..10]
  let result = ipc.read_stream(truncated)
  assert match result { Ok(_) => false, Err(_) => true }
}

test write_rejects_invalid_batch {
  let fields = [types.Field(name: "a", kind: types.Int32, nullable: true)]
  let batch = types.RecordBatch(fields: fields, columns: [types.I32Col([1])], length: 2)
  let result = ipc.write_record_batch_message(batch)
  assert match result { Ok(_) => false, Err(_) => true }
}
