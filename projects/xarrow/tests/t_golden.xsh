use src.ipc
use src.types

type SliceRange = {offset: Int, count: Int}

pure nullable_fields() -> List[types.Field] {
  [
    types.Field("id", types.Int32, true),
    types.Field("flag", types.BoolT, true),
    types.Field("text", types.Utf8, true),
    types.Field("ratio", types.Float64, true),
    types.Field("big", types.Int64, true),
  ]
}

pure nullable_source() -> types.RecordBatch {
  let fields = nullable_fields()
  types.RecordBatch(
    fields:,
    columns: [
      .I32Col([0, null, -1, 7, 2147483647, -2147483648, null, null, null, 42, -100, null, 100, null, 11, 12, null, 13]),
      .BoolCol(
        [
          null,
          true,
          false,
          null,
          true,
          false,
          null,
          null,
          null,
          true,
          false,
          true,
          null,
          false,
          true,
          null,
          false,
          true,
        ],
      ),
      .Utf8Col(["a", "héllo", null, "日本語", null, "é", null, null, null, "😀", "é", null, "x", "zz", null, "ü", "", null]),
      .F64Col([1.5, null, -2.5, 0.0, null, 3.25, null, null, null, 1.25, -4.5, null, null, -7.5, 8.5, null, 0.25, -1.25]),
      .I64Col(
        [
          0,
          -1,
          -9223372036854775807 - 1,
          9223372036854775807,
          42,
          null,
          null,
          null,
          null,
          -1234567890123,
          99,
          null,
          -99,
          0,
          7,
          null,
          -9223372036854775807,
          -2,
        ],
      ),
    ],
    length: 18,
  )
}

pure nullable_ranges() -> List[SliceRange] {
  [
    SliceRange(offset: 0, count: 0),
    SliceRange(offset: 1, count: 10),
    SliceRange(offset: 5, count: 4),
    SliceRange(offset: 6, count: 3),
    SliceRange(offset: 9, count: 5),
    SliceRange(offset: 12, count: 4),
    SliceRange(offset: 14, count: 4),
  ]
}

pure nullable_batches() -> Result[List[types.RecordBatch], Error] {
  let source = nullable_source()
  let batches: List[types.RecordBatch] = collect {
    for r in nullable_ranges() {
      let sliced = types.slice_batch(source, r.offset, r.count)?
      yield sliced
    }
  }

  Ok(batches)
}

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

test pyarrow_nullable_sliced_batches { |ctx|
  let data = (ctx.core_dir / p"fixtures/pyarrow-nullable-slices.stream").read_bytes()?
  let decoded = ipc.read_stream(data)?
  let fields = nullable_fields()
  let expected = nullable_batches()?
  assert decoded.fields == fields
  assert decoded.batches.len() == 7
  assert decoded.batches[0].length == 0
  assert decoded.batches == expected
  for col in decoded.batches[3].columns {
    assert types.column_null_count(col) == 3
  }

  let texts = if let .Utf8Col(v) = decoded.batches[1].columns[2] { v } else { [] }
  assert texts[0] == "héllo"
  assert texts[2] == "日本語"
  assert texts[8] == "😀"
  let bigs = if let .I64Col(v) = decoded.batches[1].columns[4] { v } else { [] }
  assert bigs[0] == -1
  assert bigs[1] == -9223372036854775807 - 1
  assert bigs[8] == -1234567890123
  assert bigs[9] == 99
}

test golden_nullable_stream_matches_fixture { |ctx|
  let fields = nullable_fields()
  let batches = nullable_batches()?
  let stream_value = ipc.write_stream(fields, batches)?
  let fixture = (ctx.core_dir / p"fixtures/expected_nullable_stream.hex").read_text()?
  let expected_hex = fixture.trim()
  assert stream_value.hex() == expected_hex
  let decoded = ipc.read_stream(stream_value)?
  assert decoded.fields == fields
  assert decoded.batches == batches
}
