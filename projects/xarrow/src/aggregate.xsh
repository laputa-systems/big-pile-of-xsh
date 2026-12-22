##! Aggregation over the batches of a stream.
use src.types

## One entry for each group, in order of appearance.
export type Totals = {keys: List[Str?], rows: List[Int], nulls: List[Int], sums: List[Int]}

pure key_values(col: types.Column) -> Result[List[Str?], Error] {
  match col {
    types.Utf8Col(values) => Ok(values)
    types.DictCol(data) => types.dictionary_strings(data)
    else => Err(error.failure("the key column does not hold strings"))
  }
}

pure summed_values(col: types.Column) -> Result[List[Int?], Error] {
  match col {
    types.I8Col(values) | .I16Col(values) | .I32Col(values) | .I64Col(values) => Ok(values)
    types.U8Col(values) | .U16Col(values) | .U32Col(values) => Ok(values)
    types.U64Col(values) => {
      for v in values {
        if let word = v { let _ = types.uint64_int(word)? }
      }

      Ok(values)
    }
    else => Err(error.failure("the value column does not hold integers"))
  }
}

## Add up a column of integers for each string of a key column.
export pure totals_by_key(batches: List[types.RecordBatch], key_at: Int, value_at: Int) -> Result[Totals, Error] {
  var keys = []
  var rows = []
  var nulls = []
  var sums = []
  var slots: Map[Int] = {}
  var null_slot = -1
  for batch in batches {
    let names = key_values(batch.columns[key_at])?
    let values = summed_values(batch.columns[value_at])?
    for i in range(batch.length) {
      let name = names[i]
      var slot = -1
      if name == null {
        slot = null_slot
      } else if name in slots {
        slot = slots[name]
      }

      if slot < 0 {
        slot = keys.len()
        keys += [name]
        rows += [0]
        nulls += [0]
        sums += [0]
        if name == null { null_slot = slot } else { slots[name] = slot }
      }

      rows[slot] += 1
      let v = values[i]
      if v == null {
        nulls[slot] += 1
      } else {
        let total = sums[slot]
        if (total > 0 and v > 9223372036854775807 - total) or (total < 0 and v < -9223372036854775807 - 1 - total) {
          return Err(error.failure("integer sum overflow"))
        }

        sums[slot] = total + v
      }
    }
  }

  Ok(Totals(keys:, rows:, nulls:, sums:))
}
