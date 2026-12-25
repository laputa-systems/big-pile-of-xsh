use src.compute
use src.types

pure refusal(result: Result[types.Column, Error]) -> Str {
  match result {
    Ok(_) => ""
    Err(problem) => problem.message
  }
}

test take_repeats_reorders_and_adds_nulls {
  assert compute.take(.I32Col([10, null, 30]), [2, 0, null, 1, 2])? == types.I32Col([30, 10, null, null, 30])
  assert compute.take(.I32Col([10]), [])? == types.I32Col([])
}

test take_refuses_a_position_outside_the_column {
  assert refusal(compute.take(.I32Col([1]), [1])) == "take index out of range"
  assert compute.take(.I32Col([1]), [-1]) is Err(_)
}

test take_rebuilds_list_offsets {
  let lists = types.ListCol(
    types.ListData(valid: [true, false, true, true], offsets: [1, 3, 5, 5, 6], values: .I32Col([9, 1, 2, 7, 8, 3])),
  )
  let taken = compute.take(lists, [3, 1, null, 0, 0])?
  let batch = types.RecordBatch(
    fields: [types.Field("l", .ListOf(types.Field("item", .Int32, true)), true)],
    columns: [taken],
    length: 5,
  )
  types.validate_batch(batch)
  if let .ListCol(data) = taken {
    assert data.valid == [true, false, false, true, true]
    assert data.offsets == [0, 1, 1, 1, 3, 5]
    assert data.values == types.I32Col([3, 1, 2, 1, 2])
  } else {
    assert false
  }
}

test filter_keeps_only_rows_that_are_true {
  let batch = types.RecordBatch(
    fields: [types.Field("a", .Int64, true), types.Field("s", .Utf8, true)],
    columns: [.I64Col([1, 2, null, 4]), .Utf8Col(["a", "b", "c", null])],
    length: 4,
  )
  let kept = compute.filter_batch(batch, [true, null, true, false])?
  assert kept.length == 2
  assert kept.columns[0] == types.I64Col([1, null])
  assert kept.columns[1] == types.Utf8Col(["a", "c"])
  assert compute.filter_batch(batch, [true]) is Err(_)
  assert refusal(compute.filter(batch.columns[0], [true])) == "filter mask has another length than the column"
}

test min_max_skips_nulls_and_orders_unsigned_words {
  assert compute.min_max(.I32Col([3, null, -5, 4]))? == types.I32Col([-5, 4])
  # 2^64 - 1 is stored as -1 and 2^63 as the smallest Int.
  let low = -9223372036854775807 - 1
  assert compute.min_max(.U64Col([-1, low, null, 7]))? == types.U64Col([7, -1])
  assert compute.min_max(.U64Col([-1, low]))? == types.U64Col([low, -1])
  assert compute.min_max(.I64Col([null]))? == types.I64Col([null, null])
  assert compute.min_max(.I64Col([]))? == types.I64Col([null, null])
}

test min_max_skips_nan_unless_it_is_alone {
  let nan = 0.0 / 0.0
  assert compute.min_max(.F64Col([nan, 2.5, null, -1.0, nan]))? == types.F64Col([-1.0, 2.5])
  if let .F64Col(values) = compute.min_max(.F64Col([null, nan]))? {
    assert (values[0] ?? 0.0) != (values[0] ?? 0.0)
  } else {
    assert false
  }

  assert refusal(compute.min_max(.Utf8Col(["a"]))) == "the column holds neither numbers nor times"
}
