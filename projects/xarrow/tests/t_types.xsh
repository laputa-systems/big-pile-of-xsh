use src.types

test validate_accepts_well_formed_batch {
  let batch = types.RecordBatch(
    fields: [types.Field("a", .Int32, true)],
    columns: [.I32Col([1, null])],
    length: 2,
  )
  let result = types.validate_batch(batch)
  assert result is Ok(_)
}

test validate_rejects_length_mismatch {
  let batch = types.RecordBatch(
    fields: [types.Field("a", .Int32, true)],
    columns: [.I32Col([1, 2])],
    length: 3,
  )
  let result = types.validate_batch(batch)
  assert ! (result is Ok(_))
}

test validate_rejects_kind_mismatch {
  let batch = types.RecordBatch(
    fields: [types.Field("a", .Int64, true)],
    columns: [.I32Col([1])],
    length: 1,
  )
  let result = types.validate_batch(batch)
  assert ! (result is Ok(_))
}

test validate_rejects_column_count_mismatch {
  let batch = types.RecordBatch(
    fields: [
      types.Field("a", .Int32, true),
      types.Field("b", .Int32, true),
    ],
    columns: [.I32Col([1])],
    length: 1,
  )
  let result = types.validate_batch(batch)
  assert ! (result is Ok(_))
}

test slice_column_preserves_nulls {
  let sliced = types.slice_column(.I32Col([1, null, 3, 4]), 1, 2)?
  let values = if let .I32Col(v) = sliced { v } else { [] }
  assert values.len() == 2
  assert values[0] == null
  assert values[1] == 3
}

test slice_column_rejects_out_of_range {
  let result = types.slice_column(.I32Col([1, 2]), 1, 5)
  assert ! (result is Ok(_))
}

test slice_rejects_counts_near_the_integer_limit {
  let batch = types.RecordBatch(
    fields: [types.Field("a", .Int64, true)],
    columns: [.I64Col([10, 20, 30])],
    length: 3,
  )
  let most = 9223372036854775807
  assert types.slice_batch(batch, 1, most) is Err(_)
  assert types.slice_batch(batch, most, most) is Err(_)
  assert types.slice_column(batch.columns[0], 1, most) is Err(_)
  assert types.slice_batch(batch, 3, 0)?.length == 0
  assert types.slice_batch(batch, 4, 0) is Err(_)
}

test slice_batch_recomputes_length {
  let batch = types.RecordBatch(
    fields: [types.Field("a", .Int64, true)],
    columns: [.I64Col([10, 20, 30])],
    length: 3,
  )
  let sliced = types.slice_batch(batch, 1, 2)?
  assert sliced.length == 2
  let values = if let .I64Col(v) = sliced.columns[0] { v } else { [] }
  assert values[0] == 20
  assert values[1] == 30
}

test sum_int64_skips_nulls {
  let total = types.sum_int64([1, null, 2, null, 3])?
  assert total == 6
}

test sum_int64_rejects_overflow {
  let result = types.sum_int64([9223372036854775807, 1])
  assert ! (result is Ok(_))
}

test sum_int64_empty_and_all_null {
  assert types.sum_int64([])? == 0
  assert types.sum_int64([null, null])? == 0
}

test column_null_count_and_non_null {
  assert types.column_null_count(.F64Col([1.0, null, 2.0])) == 1
  assert types.count_non_null(.F64Col([1.0, null, 2.0])) == 2
  assert types.column_null_count(.Utf8Col(["a", null, ""])) == 1
  assert types.count_non_null(.BoolCol([true, null])) == 1
}

test column_length_matches_variant {
  assert types.column_length(.Utf8Col(["a", "b"])) == 2
  assert types.column_length(.BoolCol([true])) == 1
}
