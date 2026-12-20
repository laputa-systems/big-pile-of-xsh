use src.ipc
use src.types

test golden_stream_matches_fixture {
  let fields = [
    types.Field(name: "id", kind: types.Int32, nullable: true),
    types.Field(name: "score", kind: types.Float64, nullable: true),
    types.Field(name: "name", kind: types.Utf8, nullable: true),
    types.Field(name: "active", kind: types.BoolT, nullable: true),
    types.Field(name: "big", kind: types.Int64, nullable: true),
  ]
  let batch = types.RecordBatch(
    fields: fields,
    columns: [
      types.I32Col([1, null, 3]),
      types.F64Col([1.5, 2.5, null]),
      types.Utf8Col(["ab", null, "cde"]),
      types.BoolCol([true, false, true]),
      types.I64Col([-9223372036854775807 - 1, 0, 9223372036854775807]),
    ],
    length: 3,
  )
  let stream_value = ipc.write_stream(fields, [batch])?
  let fixture = p"fixtures/expected_stream.hex".read_text()?
  let expected_hex = fixture.trim()
  assert stream_value.hex() == expected_hex
}
