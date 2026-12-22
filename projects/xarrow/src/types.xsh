##! xarrow columnar data model: primitive array types, validity, schema and record batches.
## The resolution of a timestamp column.
export enum TimeUnit { Second, Millisecond, Microsecond, Nanosecond }

## The array kinds this library reads and writes. A timestamp names its unit and time
## zone; a zone of null means wall-clock time without a zone.
export enum TypeId {
    Int32,
    Int64,
    Float64,
    BoolT,
    Utf8,
    Date32,
    Timestamp(TimeUnit, Str?),
}

## One schema field: a named, typed, nullable-or-not column.
export type Field = {name: Str, kind: TypeId, nullable: Bool}

## A schema: an ordered list of fields.
export type Schema = {fields: List[Field]}

## A materialized column. Values are nullable lists; null is `null`. Date32 counts days
## and Timestamp counts units of the field's resolution, both since 1970-01-01.
export enum Column {
    I32Col(List[Int?]),
    I64Col(List[Int?]),
    F64Col(List[Float?]),
    BoolCol(List[Bool?]),
    Utf8Col(List[Str?]),
    Date32Col(List[Int?]),
    TimestampCol(List[Int?]),
}

## A record batch: a schema plus one column per field, all of the same length.
export type RecordBatch = {fields: List[Field], columns: List[Column], length: Int}

## Build a schema from fields.
export pure make_schema(fields: List[Field]) -> Schema {
  Schema(fields)
}

## Build a field.
export pure make_field(name: Str, kind: TypeId, nullable: Bool) -> Field {
  Field(name, kind, nullable)
}

## The length of a column, or null when the column is empty in a typed sense.
export pure column_length(col: Column) -> Int {
  match col {
    I32Col(values) | I64Col(values) | Date32Col(values) | TimestampCol(values) => values.len()
    F64Col(values) => values.len()
    BoolCol(values) => values.len()
    Utf8Col(values) => values.len()
  }
}

pure count_nulls(values) {
  var count = 0
  for v in values {
    if v == null {
      count += 1
    }
  }

  count
}

## Count nulls in a column.
export pure column_null_count(col: Column) -> Int {
  match col {
    I32Col(values) | I64Col(values) | Date32Col(values) | TimestampCol(values) => count_nulls(values)
    F64Col(values) => count_nulls(values)
    BoolCol(values) => count_nulls(values)
    Utf8Col(values) => count_nulls(values)
  }
}

## Whether a column kind matches a field kind.
export pure column_matches_field(col: Column, kind: TypeId) -> Bool {
  match col {
    I32Col(_) => kind == Int32
    I64Col(_) => kind == Int64
    F64Col(_) => kind == Float64
    BoolCol(_) => kind == BoolT
    Utf8Col(_) => kind == Utf8
    Date32Col(_) => kind == Date32
    TimestampCol(_) => kind is Timestamp(_, _)
  }
}

## Check a batch against its own declared length and field kinds.
export pure validate_batch(batch: RecordBatch) -> Result[Unit, Error] {
  guard batch.columns.len() == batch.fields.len() else {
    return Err(error.failure("column count does not match field count"))
  }

  if batch.columns.is_empty() and batch.length != 0 {
    return Err(error.failure("empty batch must have length 0"))
  }

  var i = 0
  while i < batch.fields.len() {
    let field = batch.fields[i]
    let col = batch.columns[i]
    if ! column_matches_field(col, field.kind) {
      return Err(error.failure("column kind does not match field kind"))
    }

    if column_length(col) != batch.length {
      return Err(error.failure("column length does not match batch length"))
    }

    i = i + 1
  }

  Ok(())
}

## Slice a column by [offset, offset + count).
export pure slice_column(col: Column, offset: Int, count: Int) -> Result[Column, Error] {
  if offset < 0 or count < 0 or offset + count > column_length(col) {
    return Err(error.failure("slice out of range"))
  }

  match col {
    I32Col(values) => Ok(I32Col(values[offset..offset + count]))
    I64Col(values) => Ok(I64Col(values[offset..offset + count]))
    F64Col(values) => Ok(F64Col(values[offset..offset + count]))
    BoolCol(values) => Ok(BoolCol(values[offset..offset + count]))
    Utf8Col(values) => Ok(Utf8Col(values[offset..offset + count]))
    Date32Col(values) => Ok(Date32Col(values[offset..offset + count]))
    TimestampCol(values) => Ok(TimestampCol(values[offset..offset + count]))
  }
}

## Slice a record batch, preserving fields and recomputing length.
export pure slice_batch(batch: RecordBatch, offset: Int, count: Int) -> Result[RecordBatch, Error] {
  if offset < 0 or count < 0 or offset + count > batch.length {
    return Err(error.failure("slice out of range"))
  }

  var columns: List[Column] = []
  for col in batch.columns {
    let sliced = slice_column(col, offset, count)?
    columns += [sliced]
  }

  Ok(RecordBatch(fields: batch.fields, columns:, length: count))
}

## Sum the non-null values of an integer column, failing on signed overflow.
export pure sum_int64(values: List[Int?]) -> Result[Int, Error] {
  var total = 0
  for v in values {
    if v != null {
      let value = v
      if (total > 0 and value > 9223372036854775807 - total) or (total < 0 and value < -9223372036854775807 - 1 - total) {
        return Err(error.failure("integer sum overflow"))
      }

      total = total + value
    }
  }

  Ok(total)
}

## Sum the non-null values of an Int32 column.
export pure sum_int32(values: List[Int?]) -> Result[Int, Error] {
  sum_int64(values)
}

## Count non-null values in a column.
export pure count_non_null(col: Column) -> Int {
  column_length(col) - column_null_count(col)
}
