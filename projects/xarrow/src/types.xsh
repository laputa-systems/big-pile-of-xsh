##! xarrow columnar data model: primitive array types, validity, schema and record batches.
## The deepest nesting of lists and structs that is read or written. A flat field has depth 1.
export const MAX_DEPTH = 32

## The resolution of a time, timestamp or duration column.
export enum TimeUnit { Second, Millisecond, Microsecond, Nanosecond }

## The array kinds this library reads. All but DictUtf8 can also be written. A timestamp
## names its unit and time zone; a zone of null means wall-clock time without a zone.
## Time32 takes seconds or milliseconds, Time64 microseconds or nanoseconds.
## FixedBinary names its width in bytes.
export enum TypeId {
    Int32,
    Int64,
    Float64,
    BoolT,
    Utf8,
    Date32,
    Timestamp(TimeUnit, Str?),
    Int8,
    Int16,
    UInt8,
    UInt16,
    UInt32,
    UInt64,
    Float32,
    Date64,
    Time32(TimeUnit),
    Time64(TimeUnit),
    DurationOf(TimeUnit),
    Binary,
    FixedBinary(Int),
    ListOf(Field),
    StructOf(List[Field]),
    DictUtf8(DictEncoding),
}

## How a dictionary-encoded string column refers to its dictionary.
export type DictEncoding = {id: Int, index: TypeId, ordered: Bool}

## One schema field: a named, typed, nullable-or-not column.
export type Field = {name: Str, kind: TypeId, nullable: Bool}

## A schema: an ordered list of fields.
export type Schema = {fields: List[Field]}

## A list column. List i holds `values` from offsets[i] up to offsets[i + 1], so there is
## one offset more than there are lists. A null list may still span values.
export type ListData = {valid: List[Bool], offsets: List[Int], values: Column}

## A struct column. The children keep their own values and nulls where the struct is null.
export type StructData = {valid: List[Bool], children: List[Column]}

## A dictionary-encoded string column. Each index points into `dictionary`.
export type DictData = {indices: List[Int?], dictionary: List[Str?]}

## A materialized column. Values are nullable lists; null is `null`. Date32 counts days,
## Date64 milliseconds and Timestamp units of the field's resolution, all since 1970-01-01.
## TimeCol (Time32 and Time64) and DurationCol count units of the field's resolution.
## Int is signed, so U64Col holds the 64-bit word: a value of 2^63 or more is stored as
## itself minus 2^64. Read it with uint64_text or uint64_int.
## BinaryCol holds both Binary and FixedBinary.
export enum Column {
    I32Col(List[Int?]),
    I64Col(List[Int?]),
    F64Col(List[Float?]),
    BoolCol(List[Bool?]),
    Utf8Col(List[Str?]),
    Date32Col(List[Int?]),
    TimestampCol(List[Int?]),
    I8Col(List[Int?]),
    I16Col(List[Int?]),
    U8Col(List[Int?]),
    U16Col(List[Int?]),
    U32Col(List[Int?]),
    U64Col(List[Int?]),
    F32Col(List[Float?]),
    Date64Col(List[Int?]),
    TimeCol(List[Int?]),
    DurationCol(List[Int?]),
    BinaryCol(List[Bytes?]),
    ListCol(ListData),
    StructCol(StructData),
    DictCol(DictData),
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

## The integers of a column that stores one integer for each value, or null for another column.
export pure integer_values(col: Column) -> List[Int?]? {
  match col {
    I8Col(values) | I16Col(values) | I32Col(values) | I64Col(values) | U8Col(values) | U16Col(values) | U32Col(values) | U64Col(values) | Date32Col(values) | Date64Col(values) | TimeCol(values) | TimestampCol(values) | DurationCol(values) => values
    else => null
  }
}

## The length of a column.
export pure column_length(col: Column) -> Int {
  match col {
    F64Col(values) | F32Col(values) => values.len()
    BoolCol(values) => values.len()
    Utf8Col(values) => values.len()
    BinaryCol(values) => values.len()
    ListCol(data) => data.valid.len()
    StructCol(data) => data.valid.len()
    DictCol(data) => data.indices.len()
    else => (integer_values(col) ?? []).len()
  }
}

## Count nulls in a column. A dictionary-encoded column counts its null indices.
export pure column_null_count(col: Column) -> Int {
  match col {
    F64Col(values) | F32Col(values) => [v for v in values if v == null].len()
    BoolCol(values) => [v for v in values if v == null].len()
    Utf8Col(values) => [v for v in values if v == null].len()
    BinaryCol(values) => [v for v in values if v == null].len()
    ListCol(data) => [flag for flag in data.valid if ! flag].len()
    StructCol(data) => [flag for flag in data.valid if ! flag].len()
    DictCol(data) => [v for v in data.indices if v == null].len()
    else => [v for v in integer_values(col) ?? [] if v == null].len()
  }
}

## Whether a column kind matches a field kind. This does not look inside lists and structs.
export pure column_matches_field(col: Column, kind: TypeId) -> Bool {
  match col {
    I32Col(_) => kind == Int32
    I64Col(_) => kind == Int64
    F64Col(_) => kind == Float64
    BoolCol(_) => kind == BoolT
    Utf8Col(_) => kind == Utf8
    Date32Col(_) => kind == Date32
    TimestampCol(_) => kind is Timestamp(_, _)
    I8Col(_) => kind == Int8
    I16Col(_) => kind == Int16
    U8Col(_) => kind == UInt8
    U16Col(_) => kind == UInt16
    U32Col(_) => kind == UInt32
    U64Col(_) => kind == UInt64
    F32Col(_) => kind == Float32
    Date64Col(_) => kind == Date64
    TimeCol(_) => kind is Time32(_) or kind is Time64(_)
    DurationCol(_) => kind is DurationOf(_)
    BinaryCol(_) => kind == Binary or kind is FixedBinary(_)
    ListCol(_) => kind is ListOf(_)
    StructCol(_) => kind is StructOf(_)
    DictCol(_) => kind is DictUtf8(_)
  }
}

# The number of units in a day, or null when a time column of this width cannot use the unit.
pure day_units(kind: TypeId) -> Int? {
  match kind {
    Time32(unit) => {
      return 86400 when unit == Second
      return 86400000 when unit == Millisecond
      null
    }
    Time64(unit) => {
      return 86400000000 when unit == Microsecond
      return 86400000000000 when unit == Nanosecond
      null
    }
    else => null
  }
}

## Check a field kind and those inside it: units, widths, children and nesting depth.
export pure validate_kind(kind: TypeId, depth = 0) -> Result[Unit, Error] {
  return Err(error.failure("fields are nested too deeply")) when depth >= MAX_DEPTH
  match kind {
    Time32(_) | Time64(_) => return Err(error.failure("invalid time unit")) when day_units(kind) == null
    FixedBinary(width) => return Err(error.failure("fixed-size binary width must be at least 1")) when width < 1
    ListOf(item) => validate_kind(item.kind, depth + 1)
    StructOf(fields) => {
      return Err(error.failure("struct without fields is unsupported")) when fields.is_empty()
      for field in fields { validate_kind(field.kind, depth + 1) }
    }
    else => ()
  }

  Ok(())
}

# Check the values of a column, and of those inside it, against a kind that validate_kind accepted.
pure validate_column(col: Column, kind: TypeId) -> Result[Unit, Error] {
  return Err(error.failure("column kind does not match field kind")) unless column_matches_field(col, kind)

  if let TimeCol(values) = col {
    let limit = day_units(kind) ?? 0
    for v in values {
      if let ticks = v {
        return Err(error.failure("time value is outside a day")) when ticks < 0 or ticks >= limit
      }
    }
  }

  if let Date64Col(values) = col {
    for v in values {
      if let ticks = v {
        return Err(error.failure("date64 value is not a whole number of days")) when ticks % 86400000 != 0
      }
    }
  }

  if let BinaryCol(values) = col {
    if let FixedBinary(width) = kind {
      for v in values {
        if let raw = v {
          return Err(error.failure("fixed-size binary value has another width")) when raw.len() != width
        }
      }
    }
  }

  if let ListCol(data) = col {
    if let ListOf(item) = kind {
      validate_offsets(data)
      validate_column(data.values, item.kind)
    }
  }

  if let StructCol(data) = col {
    if let StructOf(fields) = kind {
      return Err(error.failure("struct column count does not match its fields")) when data.children.len() != fields.len()
      for i in range(fields.len()) {
        guard column_length(data.children[i]) == data.valid.len() else {
          return Err(error.failure("struct child length does not match the struct"))
        }

        validate_column(data.children[i], fields[i].kind)
      }
    }
  }

  if let DictCol(data) = col {
    for v in data.indices {
      if let index = v {
        if index < 0 or index >= data.dictionary.len() {
          return Err(error.failure("dictionary index out of range"))
        }
      }
    }
  }

  Ok(())
}

pure validate_offsets(data: ListData) -> Result[Unit, Error] {
  guard data.offsets.len() == data.valid.len() + 1 else {
    return Err(error.failure("list offset count does not match the list count"))
  }

  var last = 0
  for offset in data.offsets {
    return Err(error.failure("list offsets out of range")) when offset < last
    last = offset
  }

  return Err(error.failure("list offsets out of range")) when last > column_length(data.values)
  Ok(())
}

## Check a batch against its own declared length and field kinds.
export pure validate_batch(batch: RecordBatch) -> Result[Unit, Error] {
  guard batch.columns.len() == batch.fields.len() else {
    return Err(error.failure("column count does not match field count"))
  }

  if batch.columns.is_empty() and batch.length != 0 {
    return Err(error.failure("empty batch must have length 0"))
  }

  for i in range(batch.fields.len()) {
    let kind = batch.fields[i].kind
    let col = batch.columns[i]
    validate_kind(kind)
    validate_column(col, kind)
    return Err(error.failure("column length does not match batch length")) when column_length(col) != batch.length
  }

  Ok(())
}

## Slice a column by [offset, offset + count).
export pure slice_column(col: Column, offset: Int, count: Int) -> Result[Column, Error] {
  if offset < 0 or count < 0 or count > column_length(col) - offset {
    return Err(error.failure("slice out of range"))
  }

  let end = offset + count
  match col {
    I32Col(values) => Ok(I32Col(values[offset..end]))
    I64Col(values) => Ok(I64Col(values[offset..end]))
    F64Col(values) => Ok(F64Col(values[offset..end]))
    BoolCol(values) => Ok(BoolCol(values[offset..end]))
    Utf8Col(values) => Ok(Utf8Col(values[offset..end]))
    Date32Col(values) => Ok(Date32Col(values[offset..end]))
    TimestampCol(values) => Ok(TimestampCol(values[offset..end]))
    I8Col(values) => Ok(I8Col(values[offset..end]))
    I16Col(values) => Ok(I16Col(values[offset..end]))
    U8Col(values) => Ok(U8Col(values[offset..end]))
    U16Col(values) => Ok(U16Col(values[offset..end]))
    U32Col(values) => Ok(U32Col(values[offset..end]))
    U64Col(values) => Ok(U64Col(values[offset..end]))
    F32Col(values) => Ok(F32Col(values[offset..end]))
    Date64Col(values) => Ok(Date64Col(values[offset..end]))
    TimeCol(values) => Ok(TimeCol(values[offset..end]))
    DurationCol(values) => Ok(DurationCol(values[offset..end]))
    BinaryCol(values) => Ok(BinaryCol(values[offset..end]))
    ListCol(data) => Ok(
      ListCol(ListData(valid: data.valid[offset..end], offsets: data.offsets[offset..end + 1], values: data.values)),
    )
    StructCol(data) => {
      let children = [slice_column(child, offset, count)? for child in data.children]
      Ok(StructCol(StructData(valid: data.valid[offset..end], children:)))
    }
    DictCol(data) => Ok(DictCol(DictData(indices: data.indices[offset..end], dictionary: data.dictionary)))
  }
}

## Slice a record batch, preserving fields and recomputing length.
export pure slice_batch(batch: RecordBatch, offset: Int, count: Int) -> Result[RecordBatch, Error] {
  if offset < 0 or count < 0 or count > batch.length - offset {
    return Err(error.failure("slice out of range"))
  }

  var columns: List[Column] = []
  for col in batch.columns {
    let sliced = slice_column(col, offset, count)?
    columns += [sliced]
  }

  Ok(RecordBatch(fields: batch.fields, columns:, length: count))
}

## Replace the indices of a dictionary-encoded column by the strings they stand for.
export pure dictionary_strings(data: DictData) -> Result[List[Str?], Error] {
  let values = data.dictionary
  let out: List[Str?] = collect {
    for v in data.indices {
      if v == null {
        yield null
      } else {
        return Err(error.failure("dictionary index out of range")) when v < 0 or v >= values.len()
        yield values[v]
      }
    }
  }

  Ok(out)
}

## The Int of a UInt64 word, or an error when the value is 2^63 or more.
export pure uint64_int(word: Int) -> Result[Int, Error] {
  return Err(error.failure("uint64 value does not fit Int")) when word < 0
  Ok(word)
}

## The decimal text of a UInt64 word.
export pure uint64_text(word: Int) -> Str {
  return f"{word}" when word >= 0

  # The value is word + 2^64, and 2^64 is 10 * 1844674407370955160 + 16.
  let tail = word % 10 + 16
  f"{word / 10 + 1844674407370955160 + tail / 10}{tail % 10}"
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

# The kind that is left when every dictionary-encoded column is replaced by its strings.
pure plain_kind(kind: TypeId) -> TypeId {
  match kind {
    DictUtf8(_) => Utf8
    ListOf(item) => ListOf(plain_field(item))
    StructOf(fields) => StructOf([plain_field(field) for field in fields])
    else => kind
  }
}

## A field whose dictionary-encoded strings, at any depth, are plain strings.
export pure plain_field(field: Field) -> Field {
  Field(field.name, plain_kind(field.kind), field.nullable)
}

pure plain_column(col: Column) -> Result[Column, Error] {
  match col {
    DictCol(data) => Ok(Utf8Col(dictionary_strings(data)?))
    ListCol(data) => Ok(ListCol(ListData(valid: data.valid, offsets: data.offsets, values: plain_column(data.values)?)))
    StructCol(data) => {
      let children = [plain_column(child)? for child in data.children]
      Ok(StructCol(StructData(valid: data.valid, children:)))
    }
    else => Ok(col)
  }
}

## Replace dictionary-encoded columns, at any depth, by plain strings. The result can be written.
export pure plain_batch(batch: RecordBatch) -> Result[RecordBatch, Error] {
  Ok(
    RecordBatch(
      fields: [
        plain_field(field)
        for field in batch.fields
      ],
      columns: [
        plain_column(col)?
        for col in batch.columns
      ],
      length: batch.length,
    ),
  )
}
