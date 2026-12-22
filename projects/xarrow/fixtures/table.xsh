##! Table workload for the PyArrow comparison and for cost measurements.
use src.ipc
use src.types

pure table_fields() -> List[types.Field] {
  [
    types.Field("id", .Int32, true),
    types.Field("big", .Int64, true),
    types.Field("price", .Float64, true),
    types.Field("flag", .BoolT, true),
    types.Field("name", .Utf8, true),
    types.Field("day", .Date32, true),
    types.Field("at", .Timestamp(.Microsecond, "UTC"), true),
  ]
}

# fixtures/interop.py builds the same rows from the same formulas.
pure build_table(rows: Int) -> types.RecordBatch {
  types.RecordBatch(
    fields: table_fields(),
    columns: [
      .I32Col([if i % 7 == 3 { null } else { i * 31 - 1000000 } for i in range(rows)]),
      .I64Col([if i % 11 == 5 { null } else { (i * 1000003 % 2000003 - 1000001) * 1000003 } for i in range(rows)]),
      .F64Col([if i % 13 == 0 { null } else { (i % 1000).float() / 8.0 - 50.0 } for i in range(rows)]),
      .BoolCol([if i % 17 == 1 { null } else { i % 3 == 0 } for i in range(rows)]),
      .Utf8Col([if i % 5 == 4 { null } else { f"row-{i % 1000}-é" } for i in range(rows)]),
      .Date32Col([if i % 19 == 2 { null } else { i % 40000 - 10000 } for i in range(rows)]),
      .TimestampCol([if i % 23 == 3 { null } else { 1700000000000000 + i * 1000001 } for i in range(rows)]),
    ],
    length: rows,
  )
}

pure first_batch(data: Bytes) -> Result[types.RecordBatch, Error] {
  ipc.read_stream(data)?.batches.get(0) ?? types.RecordBatch(fields: [], columns: [], length: 0)
}

# Sum and non-null count of the two integer columns.
pure describe(batch: types.RecordBatch) -> Result[Str, Error] {
  let small = if let .I32Col(values) = batch.columns[0] { values } else { [] }
  let large = if let .I64Col(values) = batch.columns[1] { values } else { [] }
  Ok(
    f"{types.sum_int32(small)?} {types.count_non_null(batch.columns[0])} {types.sum_int64(large)?} {types.count_non_null(batch.columns[1])}",
  )
}

## Build ROWS in memory.
cli main build(rows: Int) {
  print f"{build_table(rows).length}"
}

## Build ROWS and write them as a stream.
cli main encode(rows: Int, output: Path) [fs, error] {
  let batch = build_table(rows)
  output.write(ipc.write_stream(batch.fields, [batch])?)
}

## Encode ROWS, decode them and sum the integer columns of all of them and of the middle half.
cli main round(rows: Int) [error] {
  let batch = build_table(rows)
  let decoded = first_batch(ipc.write_stream(batch.fields, [batch])?)?
  print (describe(decoded)?)
  print (describe(types.slice_batch(decoded, rows / 4, rows / 2)?)?)
}

## Read the file without decoding it.
cli main load(input: Path) [fs, error] {
  print f"{input.read_bytes()?.len()}"
}

## Decode a stream.
cli main decode(input: Path) [fs, error] {
  print f"{first_batch(input.read_bytes()?)?.length}"
}

## Decode a stream and sum its two integer columns.
cli main total(input: Path) [fs, error] {
  print (describe(first_batch(input.read_bytes()?)?)?)
}

## Decode a stream, sum the integer columns of COUNT rows from OFFSET and write those rows.
cli main slice(input: Path, offset: Int, count: Int, output: Path) [fs, error] {
  let part = types.slice_batch(first_batch(input.read_bytes()?)?, offset, count)?
  print (describe(part)?)
  output.write(ipc.write_stream(part.fields, [part])?)
}

## Decode every batch of a stream and write them again.
cli main copy(input: Path, output: Path) [fs, error] {
  let decoded = ipc.read_stream(input.read_bytes()?)?
  output.write(ipc.write_stream(decoded.fields, decoded.batches)?)
}
