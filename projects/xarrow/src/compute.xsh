##! Filter, take, minimum and maximum over the columns and batches of types.xsh.
use src.types

pure picked_list(data: types.ListData, indices: List[Int?]) -> types.ListData {
  var offsets = [0]
  var end = 0
  let inner: List[Int?] = collect {
    for i in indices {
      if let at = i {
        if data.valid[at] {
          end += data.offsets[at + 1] - data.offsets[at]
          for item in range(data.offsets[at], data.offsets[at + 1]) { yield item }
        }
      }

      offsets += [end]
    }
  }

  types.ListData(
    valid: [if i == null { false } else { data.valid[i] } for i in indices],
    offsets:,
    values: picked(data.values, inner),
  )
}

pure picked(col: types.Column, indices: List[Int?]) -> types.Column {
  match col {
    types.I8Col(values) => .I8Col([if i == null { null } else { values[i] } for i in indices])
    types.I16Col(values) => .I16Col([if i == null { null } else { values[i] } for i in indices])
    types.I32Col(values) => .I32Col([if i == null { null } else { values[i] } for i in indices])
    types.I64Col(values) => .I64Col([if i == null { null } else { values[i] } for i in indices])
    types.U8Col(values) => .U8Col([if i == null { null } else { values[i] } for i in indices])
    types.U16Col(values) => .U16Col([if i == null { null } else { values[i] } for i in indices])
    types.U32Col(values) => .U32Col([if i == null { null } else { values[i] } for i in indices])
    types.U64Col(values) => .U64Col([if i == null { null } else { values[i] } for i in indices])
    types.Date32Col(values) => .Date32Col([if i == null { null } else { values[i] } for i in indices])
    types.Date64Col(values) => .Date64Col([if i == null { null } else { values[i] } for i in indices])
    types.TimeCol(values) => .TimeCol([if i == null { null } else { values[i] } for i in indices])
    types.TimestampCol(values) => .TimestampCol([if i == null { null } else { values[i] } for i in indices])
    types.DurationCol(values) => .DurationCol([if i == null { null } else { values[i] } for i in indices])
    types.F32Col(values) => .F32Col([if i == null { null } else { values[i] } for i in indices])
    types.F64Col(values) => .F64Col([if i == null { null } else { values[i] } for i in indices])
    types.BoolCol(values) => .BoolCol([if i == null { null } else { values[i] } for i in indices])
    types.Utf8Col(values) => .Utf8Col([if i == null { null } else { values[i] } for i in indices])
    types.BinaryCol(values) => .BinaryCol([if i == null { null } else { values[i] } for i in indices])
    types.DictCol(data) => .DictCol(
      types.DictData(
        indices: [if i == null { null } else { data.indices[i] } for i in indices],
        dictionary: data.dictionary,
      ),
    )
    types.StructCol(data) => .StructCol(
      types.StructData(
        valid: [if i == null { false } else { data.valid[i] } for i in indices],
        children: [picked(child, indices) for child in data.children],
      ),
    )
    types.ListCol(data) => .ListCol(picked_list(data, indices))
  }
}

## The rows at the given positions, in that order. A position may repeat, and a null position
## gives a null row. A position outside the column is an error.
export pure take(col: types.Column, indices: List[Int?]) -> Result[types.Column, Error] {
  let length = types.column_length(col)
  for i in indices {
    if let at = i {
      return Err(error.failure("take index out of range")) when at < 0 or at >= length
    }
  }

  Ok(picked(col, indices))
}

## The positions where a mask is true. A null in the mask counts as false.
export pure selected(mask: List[Bool?]) -> List[Int?] {
  [i for i in range(mask.len()) if mask[i] == true]
}

## The rows where the mask is true, in their order. A null in the mask drops the row.
export pure filter(col: types.Column, mask: List[Bool?]) -> Result[types.Column, Error] {
  return Err(error.failure("filter mask has another length than the column")) when mask.len() != types.column_length(col)
  Ok(picked(col, selected(mask)))
}

## Take the same rows of every column of a batch.
export pure take_batch(batch: types.RecordBatch, indices: List[Int?]) -> Result[types.RecordBatch, Error] {
  Ok(
    types.RecordBatch(
      fields: batch.fields,
      columns: [take(col, indices)? for col in batch.columns],
      length: indices.len(),
    ),
  )
}

## Keep the rows of a batch where the mask is true.
export pure filter_batch(batch: types.RecordBatch, mask: List[Bool?]) -> Result[types.RecordBatch, Error] {
  return Err(error.failure("filter mask has another length than the batch")) when mask.len() != batch.length
  take_batch(batch, selected(mask))
}

pure extreme_positions(values: List[Int?], unsigned: Bool) -> List[Int?] {
  var low = null
  var high = null
  var smallest = 0
  var largest = 0
  for i in range(values.len()) {
    if let word = values[i] {
      # A UInt64 word of 2^63 or more is stored as a negative number and sorts after the others.
      var value = word
      if unsigned {
        value = if word < 0 { word + 9223372036854775807 + 1 } else { word - 9223372036854775807 - 1 }
      }

      if low == null or value < smallest {
        low = i
        smallest = value
      }

      if high == null or value > largest {
        high = i
        largest = value
      }
    }
  }

  [low, high]
}

pure float_positions(values: List[Float?]) -> List[Int?] {
  var low = null
  var high = null
  var smallest = 0.0
  var largest = 0.0
  var unordered = null
  for i in range(values.len()) {
    if let value = values[i] {
      if value != value {
        unordered = i
      } else {
        if low == null or value < smallest {
          low = i
          smallest = value
        }

        if high == null or value > largest {
          high = i
          largest = value
        }
      }
    }
  }

  if low == null { [unordered, unordered] } else { [low, high] }
}

## The smallest and the largest value of a number, date, time or duration column, as a column
## of the same kind with two rows. Nulls are skipped, and NaN too unless nothing else is left.
## Both rows are null for a column without values.
export pure min_max(col: types.Column) -> Result[types.Column, Error] {
  match col {
    types.F64Col(values) | .F32Col(values) => Ok(picked(col, float_positions(values)))
    else => {
      let values = types.integer_values(col)
      return Err(error.failure("the column holds neither numbers nor times")) when values == null
      Ok(picked(col, extreme_positions(values, col is .U64Col(_))))
    }
  }
}
