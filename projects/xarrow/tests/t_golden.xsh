use src.ipc
use src.types

test golden_stream_matches_fixture { |ctx|
  let fields = [
    types.Field("id", types.Int32, true),
    types.Field("score", types.Float64, true),
    types.Field("name", types.Utf8, true),
    types.Field("active", types.BoolT, true),
    types.Field("big", types.Int64, true),
  ]
  let batch = types.RecordBatch(
    fields:,
    columns: [
      .I32Col([1, null, 3]),
      .F64Col([1.5, 2.5, null]),
      .Utf8Col(["ab", null, "cde"]),
      .BoolCol([true, false, true]),
      .I64Col([-9223372036854775807 - 1, 0, 9223372036854775807]),
    ],
    length: 3,
  )
  let stream_value = ipc.write_stream(fields, [batch])?
  let fixture = (ctx.core_dir / p"fixtures/expected_stream.hex").read_text()?
  let expected_hex = fixture.trim()
  assert stream_value.hex() == expected_hex
  let reference = (ctx.core_dir / p"fixtures/pyarrow.stream").read_bytes()?
  let decoded = ipc.read_stream(reference)?
  assert decoded.fields == fields
  assert decoded.batches == [batch]
}

test pyarrow_sliced_batches { |ctx|
  let data = (ctx.core_dir / p"fixtures/pyarrow-slices.stream").read_bytes()?
  let decoded = ipc.read_stream(data)?
  let fields = [types.Field("i", .Int32, true), types.Field("b", .BoolT, true), types.Field("s", .Utf8, true)]
  assert decoded.fields == fields
  let middle: List[types.Column] = [.I32Col([2, 3, 4]), .BoolCol([false, true, null]), .Utf8Col(["b", null, "cd"])]
  assert decoded.batches == [
    types.RecordBatch(fields:, columns: [.I32Col([]), .BoolCol([]), .Utf8Col([])], length: 0),
    types.RecordBatch(fields:, columns: [.I32Col([1, 2]), .BoolCol([true, false]), .Utf8Col(["a", "b"])], length: 2),
    types.RecordBatch(fields:, columns: middle, length: 3),
    types.RecordBatch(fields:, columns: [.I32Col([5]), .BoolCol([true]), .Utf8Col(["e"])], length: 1),
  ]
}
