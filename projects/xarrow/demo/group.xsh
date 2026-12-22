##! Group the rows of an Arrow IPC stream by a string column and describe an integer column.
##! Usage, from projects/xarrow: xsh demo/group.xsh INPUT KEY VALUE
##! Prints one line for each group, in order of appearance: the key as JSON, its rows, its
##! null values, the sum and the mean of the other values. A group without any has null for both.
use src.aggregate
use src.ipc
use src.types

pure column_index(fields: List[types.Field], name: Str) -> Result[Int, Error] {
  let found = [i for i in range(fields.len()) if fields[i].name == name]
  return Err(error.failure(f"the stream has {found.len()} columns named {name}")) when found.len() != 1
  Ok(found[0])
}

cli main(input: Path, key: Str, value: Str) [fs, error] {
  let decoded = ipc.read_stream(input.read_bytes()?)?
  let key_at = column_index(decoded.fields, key)?
  let totals = aggregate.totals_by_key(decoded.batches, key_at, column_index(decoded.fields, value)?)?
  for i in range(totals.keys.len()) {
    let label = if let name = totals.keys[i] { json.encode(name)? } else { "null" }
    let present = totals.rows[i] - totals.nulls[i]
    let sum = totals.sums[i]
    let summary = if present == 0 { "null\tnull" } else { f"{sum}\t{sum.float() / present.float()}" }
    print f"{label}\t{totals.rows[i]}\t{totals.nulls[i]}\t{summary}"
  }
}
