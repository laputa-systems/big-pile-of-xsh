##! Named prepared statements, typed binary values and bounded portals.
##!
##! Every operation is one `pg.exchange`, so after an error the connection
##! is either in step with the server or closed, as described there. An
##! error does not carry the new connection record, so call `refresh` to
##! learn the transaction status after one.

use src.pg

## A date or timestamp. `At` counts days (date) or microseconds (timestamp,
## timestamptz) from 2000-01-01 00:00, for timestamptz in UTC. The top of the
## timestamp range does not fit an Int counted from 1970.
export enum Moment { At(Int), Infinity, NegativeInfinity }

## One value, sent and received in binary format. An array has one dimension,
## and each element is `SqlNull` or a value of its element type.
export enum PgValue {
    SqlNull,
    Boolean(Bool),
    Int2(Int),
    Int4(Int),
    Int8(Int),
    Float4(Float),
    Float8(Float),
    Text(Str),
    Bytea(Bytes),
    Numeric(Str),
    Date(Moment),
    Timestamp(Moment),
    Timestamptz(Moment),
    Uuid(Str),
    Json(Str),
    Jsonb(Str),
    Array(List[PgValue]),
}

## A statement the server holds until `close_statement` or disconnect.
export type Statement = {name: Str, param_types: List[Int], columns: List[pg.Column]}

## A bound statement. It ends with its transaction. The name alone tells
## the server which portal to read, so do not use a `Portal` after its name
## was bound again. `fetch` refuses it only if the columns differ.
export type Portal = {name: Str, columns: List[pg.Column]}

## The connection and the new statement.
export type StatementOutcome = {conn: pg.PgConn, statement: Statement}

## The connection and the new portal.
export type PortalOutcome = {conn: pg.PgConn, portal: Portal}

## Typed rows. `suspended` means that the row limit ended the read, and
## `command_tag` is then empty.
export type Batch = {
  conn: pg.PgConn,
  columns: List[pg.Column],
  rows: List[List[PgValue]],
  command_tag: Str,
  suspended: Bool,
}

## The int2 Oid.
export const OID_INT2 = 21

## The bytea Oid.
export const OID_BYTEA = 17

## The varchar Oid, handled as text.
export const OID_VARCHAR = 1043

## The numeric Oid.
export const OID_NUMERIC = 1700

## The json Oid.
export const OID_JSON = 114

## The jsonb Oid.
export const OID_JSONB = 3802

## The date Oid.
export const OID_DATE = 1082

## The timestamp Oid.
export const OID_TIMESTAMP = 1114

## The timestamptz Oid.
export const OID_TIMESTAMPTZ = 1184

## The uuid Oid.
export const OID_UUID = 2950

## Element type of each supported array type.
export const ARRAY_ELEMENTS: Map[Int, Int] = {
  [1000]: 16,
  [1001]: 17,
  [1005]: 21,
  [1007]: 23,
  [1016]: 20,
  [1021]: 700,
  [1022]: 701,
  [1009]: 25,
  [1015]: 1043,
  [1231]: 1700,
  [199]: 114,
  [3807]: 3802,
  [1182]: 1082,
  [1115]: 1114,
  [1185]: 1184,
  [2951]: 2950,
}

## Days from 1970-01-01 to 2000-01-01, the zero of a date.
export const EPOCH_DAYS = 10957

# First and last day and microsecond that PostgreSQL stores: from 4714-11-24 BC to
# 5874897-12-31, or to the end of 294276.
const FIRST_DAY = -2451545

const LAST_DAY = 2145031948

const FIRST_MICROSECOND = -211813488000000000

const LAST_MICROSECOND = 9223371331199999999

const MAX_BIND = 16777216

# PostgreSQL truncates longer names, so two of them could collide.
const MAX_NAME = 63

const MAX_INTEGER_DIGITS = 131072

const MAX_SCALE = 16383

pure check_name(name: Str) -> Result[Unit, pg.PgError] {
  fail .Protocol("a name needs 1 to 63 bytes") when name == "" or name.byte_len() > MAX_NAME
  fail .Protocol("NUL in a name") when "\0" in name
}

pure check_types(columns: List[pg.Column]) -> Result[Unit, pg.PgError] {
  for column in columns {
    fail .Protocol(f"unsupported type {column.type_oid} in column {column.name}") unless supported(column.type_oid)
  }
}

pure supported(oid: Int) -> Bool {
  oid in ARRAY_ELEMENTS or oid in [
    pg.OID_BOOL,
    OID_INT2,
    pg.OID_INT4,
    pg.OID_INT8,
    pg.OID_FLOAT4,
    pg.OID_FLOAT8,
    pg.OID_TEXT,
    OID_VARCHAR,
    OID_BYTEA,
    OID_NUMERIC,
    OID_DATE,
    OID_TIMESTAMP,
    OID_TIMESTAMPTZ,
    OID_UUID,
    OID_JSON,
    OID_JSONB,
  ]
}

pure signed(value: Int, width: Int) -> Result[Bytes, pg.PgError] {
  if let Ok(data) = bytes.pack_signed(value, width, "big") { return Ok(data) }
  fail .Protocol(f"{value} does not fit {width} bytes")
}

pure read_signed(data: Bytes, width: Int) -> Result[Int, pg.PgError] {
  fail .Protocol(f"expected {width} bytes, got {data.len()}") when data.len() != width
  if let Ok(value) = bytes.unpack_signed(data, 0, width, "big") { return Ok(value) }
  fail .Protocol("integer is truncated")
}

## Binary form of a value for a parameter type. `SqlNull` fits every type.
export pure encode_value(oid: Int, value: PgValue) -> Result[Bytes?, pg.PgError] {
  match value {
    SqlNull => return Ok(null)
    Boolean(flag) => return Ok(pg.one_byte(if flag { 1 } else { 0 })?) when oid == pg.OID_BOOL
    Int2(number) => return Ok(signed(number, 2)?) when oid == OID_INT2
    Int4(number) => return Ok(signed(number, 4)?) when oid == pg.OID_INT4
    Int8(number) => return Ok(signed(number, 8)?) when oid == pg.OID_INT8
    Float4(number) => return Ok(encode_float4(number)?) when oid == pg.OID_FLOAT4
    Float8(number) => return Ok(packed_float(number, "binary64")?) when oid == pg.OID_FLOAT8
    Text(text) => return Ok(plain_text(text)?) when oid == pg.OID_TEXT or oid == OID_VARCHAR
    Bytea(data) => return Ok(data) when oid == OID_BYTEA
    Numeric(text) => return Ok(encode_numeric(text)?) when oid == OID_NUMERIC
    Date(moment) => return Ok(signed(moment_number(moment, 32, FIRST_DAY, LAST_DAY)?, 4)?) when oid == OID_DATE
    Timestamp(moment) => return Ok(encode_microseconds(moment)?) when oid == OID_TIMESTAMP
    Timestamptz(moment) => return Ok(encode_microseconds(moment)?) when oid == OID_TIMESTAMPTZ
    Uuid(text) => return Ok(encode_uuid(text)?) when oid == OID_UUID
    Json(text) => return Ok(plain_text(text)?) when oid == OID_JSON
    Jsonb(text) => return Ok(bytes.concat([b"\x01", plain_text(text)?])) when oid == OID_JSONB
    Array(items) => if let Ok(element) = ARRAY_ELEMENTS.get(oid) { return Ok(encode_array(element, items)?) }
  }

  fail .Protocol(f"value does not match parameter type {oid}")
}

## Read the binary form of a value of the given type.
export pure decode_value(oid: Int, data: Bytes) -> Result[PgValue, pg.PgError] {
  if oid == pg.OID_BOOL {
    let flag = read_signed(data, 1)?
    fail .Protocol("invalid bool") unless flag in [0, 1]
    return Ok(Boolean(flag == 1))
  }

  return Ok(Int2(read_signed(data, 2)?)) when oid == OID_INT2
  return Ok(Int4(read_signed(data, 4)?)) when oid == pg.OID_INT4
  return Ok(Int8(read_signed(data, 8)?)) when oid == pg.OID_INT8

  return Ok(Float4(read_float(data, 4, "binary32")?)) when oid == pg.OID_FLOAT4
  return Ok(Float8(read_float(data, 8, "binary64")?)) when oid == pg.OID_FLOAT8

  return Ok(Text(pg.utf8_of(data)?)) when oid == pg.OID_TEXT or oid == OID_VARCHAR
  return Ok(Bytea(data)) when oid == OID_BYTEA
  return Ok(Numeric(decode_numeric(data)?)) when oid == OID_NUMERIC
  return Ok(Date(moment_of(read_signed(data, 4)?, 32, FIRST_DAY, LAST_DAY)?)) when oid == OID_DATE
  return Ok(Timestamp(decode_microseconds(data)?)) when oid == OID_TIMESTAMP
  return Ok(Timestamptz(decode_microseconds(data)?)) when oid == OID_TIMESTAMPTZ
  return Ok(Uuid(decode_uuid(data)?)) when oid == OID_UUID
  return Ok(Json(pg.utf8_of(data)?)) when oid == OID_JSON

  if oid == OID_JSONB {
    fail .Protocol("unsupported jsonb version") when data.byte_at(0) != 1
    return Ok(Jsonb(pg.utf8_of(data[1..])?))
  }

  if let Ok(element) = ARRAY_ELEMENTS.get(oid) { return Ok(Array(decode_array(element, data)?)) }

  fail .Protocol(f"unsupported type {oid}")
}

pure plain_text(text: Str) -> Result[Bytes, pg.PgError] {
  fail .Protocol("NUL in text parameter") when "\0" in text
  pg.text_bytes(text)
}

pure packed_float(value: Float, format: Str) -> Result[Bytes, pg.PgError] {
  if let Ok(data) = bytes.pack_float(value, format, "big") { return Ok(data) }
  fail .Protocol("could not pack a float")
}

pure read_float(data: Bytes, width: Int, format: Str) -> Result[Float, pg.PgError] {
  fail .Protocol(f"expected {width} bytes, got {data.len()}") when data.len() != width
  if let Ok(value) = bytes.unpack_float(data, 0, format, "big") { return Ok(value) }
  fail .Protocol("float is truncated")
}

# The nearest float4. As in a cast on the server, a number that would become
# infinite or zero is refused.
pure encode_float4(value: Float) -> Result[Bytes, pg.PgError] {
  let data = packed_float(value, "binary32")?
  let bits = data.hex()
  let infinite = packed_float(value, "binary64")?.hex() in ["7ff0000000000000", "fff0000000000000"]
  fail .Protocol("value is out of range for float4") when bits in ["7f800000", "ff800000"] and ! infinite
  fail .Protocol("value is out of range for float4") when bits in ["00000000", "80000000"] and value != 0.0

  data
}

# PostgreSQL keeps infinity as the largest or smallest integer of the width.
pure moment_number(moment: Moment, bits: Int, first: Int, last: Int) -> Result[Int, pg.PgError] {
  let most = if bits == 32 { 2147483647 } else { 9223372036854775807 }
  match moment {
    Infinity => Ok(most)
    NegativeInfinity => Ok(-most - 1)
    At(number) => {
      fail .Protocol(f"{number} is out of range for a date or timestamp") when number < first or number > last
      Ok(number)
    }
  }
}

pure moment_of(number: Int, bits: Int, first: Int, last: Int) -> Result[Moment, pg.PgError] {
  let most = if bits == 32 { 2147483647 } else { 9223372036854775807 }
  return Ok(Infinity) when number == most
  return Ok(NegativeInfinity) when number == -most - 1
  fail .Protocol(f"{number} is out of range for a date or timestamp") when number < first or number > last
  Ok(At(number))
}

pure encode_microseconds(moment: Moment) -> Result[Bytes, pg.PgError] {
  signed(moment_number(moment, 64, FIRST_MICROSECOND, LAST_MICROSECOND)?, 8)
}

pure decode_microseconds(data: Bytes) -> Result[Moment, pg.PgError] {
  moment_of(read_signed(data, 8)?, 64, FIRST_MICROSECOND, LAST_MICROSECOND)
}

# Text as 8-4-4-4-12 hexadecimal digits, read in either case.
pure encode_uuid(text: Str) -> Result[Bytes, pg.PgError] {
  fail .Protocol("not a UUID") unless rx"\A[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z".matches(text)
  let digits = text.split("-").join("")
  let words = collect {
    for i in range(4) {
      if let Ok(word) = f"0x{digits.byte_slice(i * 8, 8)}".parse_int() {
        yield pg.i32_bytes(word)?
      } else {
        fail .Protocol("not a UUID")
      }
    }
  }
  bytes.concat(words)
}

pure decode_uuid(data: Bytes) -> Result[Str, pg.PgError] {
  fail .Protocol(f"expected 16 bytes, got {data.len()}") when data.len() != 16
  let digits = data.hex()
  Ok(f"{digits[..8]}-{digits[8..12]}-{digits[12..16]}-{digits[16..20]}-{digits[20..]}")
}

# Header of an array: dimensions, whether it may hold NULL, element type, and
# a length and lower bound for each dimension.
pure encode_array(element: Int, items: List[PgValue]) -> Result[Bytes, pg.PgError] {
  let nulls = SqlNull in items
  let head = [
    pg.i32_bytes(if items.is_empty() { 0 } else { 1 })?,
    pg.i32_bytes(if nulls { 1 } else { 0 })?,
    pg.i32_bytes(element)?,
  ]
  return Ok(bytes.concat(head)) when items.is_empty()

  let fields = collect {
    for item in items {
      if let data = encode_value(element, item)? {
        yield @[signed(data.len(), 4)?, data]
      } else {
        yield signed(-1, 4)?
      }
    }
  }
  bytes.concat([@head, pg.i32_bytes(items.len())?, pg.i32_bytes(1)?, @fields])
}

pure decode_array(element: Int, data: Bytes) -> Result[List[PgValue], pg.PgError] {
  let dimensions = pg.be32_at(data, 0)?
  fail .Protocol("invalid array flags") unless pg.be32_at(data, 4)? in [0, 1]
  fail .Protocol("array has another element type") when pg.be32_at(data, 8)? != element
  if dimensions == 0 {
    fail .Protocol("trailing bytes in an empty array") when data.len() != 12
    return Ok([])
  }

  fail .Protocol("arrays of several dimensions are not supported") when dimensions != 1
  fail .Protocol("arrays that do not start at 1 are not supported") when pg.be32_signed_at(data, 16)? != 1
  let count = pg.be32_signed_at(data, 12)?
  fail .Protocol("invalid array length") when count < 1 or count > (data.len() - 20) / 4
  read_fields(data, 20, [element for _ in range(count)])
}

## Exact numeric from decimal text: an optional sign, digits, and an
## optional point followed by digits, or NaN, Infinity or -Infinity.
export pure encode_numeric(text: Str) -> Result[Bytes, pg.PgError] {
  return numeric_frame([], 0, 49152, 0) when text == "NaN"
  return numeric_frame([], 0, 53248, 32) when text == "Infinity"
  return numeric_frame([], 0, 61440, 32) when text == "-Infinity"
  fail .Protocol("numeric text is too long") when text.byte_len() > MAX_INTEGER_DIGITS + MAX_SCALE + 2
  fail .Protocol("not a decimal number") unless rx"\A[+-]?[0-9]+(?:\.[0-9]+)?\z".matches(text)

  let parts = rx"\A[+-]".replace(text, with: "").split(".")
  let whole = strip_zeros(parts[0])
  let fraction = if parts.len() == 2 { parts[1] } else { "" }
  let scale = fraction.byte_len()
  fail .Protocol("too many digits before the point") when whole.byte_len() > MAX_INTEGER_DIGITS
  fail .Protocol("too many digits after the point") when scale > MAX_SCALE

  let left = "000"[..(4 - whole.byte_len() % 4) % 4]
  let right = "000"[..(4 - scale % 4) % 4]
  let digits = left + whole + fraction + right
  var groups = [pg.text_to_int(digits.byte_slice(i * 4, 4))? for i in range(digits.byte_len() / 4)]
  var weight = (left + whole).byte_len() / 4 - 1
  var first = 0
  while first < groups.len() and groups[first] == 0 { first += 1 }

  var last = groups.len()
  while last > first and groups[last - 1] == 0 { last -= 1 }

  groups = groups[first..last]
  weight = if groups.is_empty() { 0 } else { weight - first }
  let sign = if text.starts_with("-") and ! groups.is_empty() { 16384 } else { 0 }
  numeric_frame(groups, weight, sign, scale)
}

pure numeric_frame(groups: List[Int], weight: Int, sign: Int, scale: Int) -> Result[Bytes, pg.PgError] {
  let head = [pg.i16_bytes(groups.len())?, signed(weight, 2)?, pg.i16_bytes(sign)?, pg.i16_bytes(scale)?]
  bytes.concat(head + [pg.i16_bytes(group)? for group in groups])
}

## Exact decimal text of a binary numeric, with the scale the server sent.
export pure decode_numeric(data: Bytes) -> Result[Str, pg.PgError] {
  let count = pg.be16_at(data, 0)?
  let weight = pg.be16_signed_at(data, 2)?
  let sign = pg.be16_at(data, 4)?
  let scale = pg.be16_at(data, 6)?
  fail .Protocol("numeric length does not match its digit count") when data.len() != 8 + 2 * count
  return Ok("NaN") when sign == 49152
  return Ok("Infinity") when sign == 53248
  return Ok("-Infinity") when sign == 61440
  fail .Protocol("invalid numeric sign") unless sign in [0, 16384]
  fail .Protocol("invalid numeric scale") when scale > MAX_SCALE

  let groups = [pg.be16_at(data, 8 + 2 * i)? for i in range(count)]
  for group in groups { fail .Protocol("invalid numeric digit") when group > 9999 }

  let whole = if weight < 0 {
    ""
  } else {
    strip_zeros([f"{digit_group(groups, i):04}" for i in range(weight + 1)].join(""))
  }
  let places = (scale + 3) / 4
  let padded = [f"{digit_group(groups, weight + 1 + i):04}" for i in range(places)].join("")
  fail .Protocol("numeric digits exceed its scale") when count > weight + 1 + places
  fail .Protocol("numeric digits exceed its scale") unless strip_zeros(padded[scale..]) == ""

  let fraction = if scale > 0 { "." + padded[..scale] } else { "" }
  (if sign == 16384 { "-" } else { "" }) + (if whole == "" { "0" } else { whole }) + fraction
}

pure strip_zeros(digits: Str) -> Str {
  rx"\A0+".replace(digits, with: "")
}

pure digit_group(groups: List[Int], index: Int) -> Int {
  if index >= 0 and index < groups.len() { groups[index] } else { 0 }
}

## Bind message with binary parameters and binary results.
export pure bind_typed(portal: Str, statement: Statement, params: List[PgValue]) -> Result[Bytes, pg.PgError] {
  guard params.len() == statement.param_types.len() else {
    fail .Protocol(f"statement takes {statement.param_types.len()} parameters, got {params.len()}")
  }

  var size = 0
  let fields = collect {
    for i, param in params {
      if let data = encode_value(statement.param_types[i], param)? {
        size += data.len() + 4
        fail .Protocol("Bind exceeds 16 MiB guard") when size > MAX_BIND - 256
        yield @[signed(data.len(), 4)?, data]
      } else {
        size += 4
        yield signed(-1, 4)?
      }
    }
  }
  let head = [
    pg.text_bytes(f"{portal}\0{statement.name}\0")?,
    pg.i16_bytes(1)?,
    pg.i16_bytes(1)?,
    pg.i16_bytes(params.len())?,
  ]
  let tail = [pg.i16_bytes(1)?, pg.i16_bytes(1)?]
  pg.framed_message("B", bytes.concat([@head, @fields, @tail]))
}

# Parameter types of a ParameterDescription.
pure parse_parameter_types(body: Bytes) -> Result[List[Int], pg.PgError] {
  let count = pg.be16_at(body, 0)?
  fail .Protocol("malformed ParameterDescription") when body.len() != 2 + 4 * count
  [pg.be32_at(body, 2 + 4 * i)? for i in range(count)]
}

proc exchange(conn: pg.PgConn, frames: List[Bytes], cancel_after: Duration? = null) -> Result[pg.Exchange, pg.PgError] {
  pg.exchange(conn, [@frames, pg.sync_message()?], true, cancel_after:)
}

# Columns from RowDescription or NoData.
pure described(message: pg.WireMessage) -> Result[List[pg.Column], pg.PgError] {
  return Ok([]) when message.kind == "n"
  fail .Protocol("missing description") when message.kind != "T"
  pg.parse_row_description(message.body)
}

pure typed_row(body: Bytes, types: List[Int]) -> Result[List[PgValue], pg.PgError] {
  fail .Protocol("DataRow field count mismatch") when pg.be16_at(body, 0)? != types.len()
  read_fields(body, 2, types)
}

# Values with a length before each, up to the end of the data.
pure read_fields(data: Bytes, start: Int, types: List[Int]) -> Result[List[PgValue], pg.PgError] {
  var offset = start
  let values: List[PgValue] = collect {
    for oid in types {
      let length = pg.be32_signed_at(data, offset)?
      offset += 4
      if length == -1 {
        yield SqlNull
      } else {
        fail .Protocol("invalid field length") when length < 0 or offset + length > data.len()
        yield decode_value(oid, data.slice(offset, length))?
        offset += length
      }
    }
  }
  fail .Protocol("trailing bytes after the last field") when offset != data.len()
  values
}

# Rows and end of an Execute whose replies begin at `start`.
pure batch(done: pg.Exchange, start: Int, columns: List[pg.Column], max_rows: Int) -> Result[Batch, pg.PgError] {
  let last = done.messages.len() - 1
  fail .Protocol("missing Execute completion") when last < start
  fail .Protocol("server exceeded Execute row limit") when last - start > max_rows
  let types = [column.type_oid for column in columns]
  let rows: List[List[PgValue]] = collect {
    for i in range(start, last) {
      fail .Protocol("unexpected message among rows") when done.messages[i].kind != "D"
      yield typed_row(done.messages[i].body, types)?
    }
  }
  let end = done.messages[last]
  let tag = if end.kind == "C" { pg.cstr_at(end.body, 0)?.value } else { "" }
  fail .Protocol("missing Execute completion") unless end.kind in ["C", "s", "I"]
  fail .Protocol("invalid suspension") when end.kind == "s" and rows.len() != max_rows
  Ok(Batch(conn: done.conn, columns:, rows:, command_tag: tag, suspended: end.kind == "s"))
}

pure check_limit(max_rows: Int) -> Result[Unit, pg.PgError] {
  if max_rows < 1 or max_rows > pg.MAX_EXTENDED_ROWS {
    fail .Protocol(f"max_rows must be between 1 and {pg.MAX_EXTENDED_ROWS}")
  }
}

## Prepare a named statement. Type 0, or a shorter list, leaves the type
## of a parameter to the server.
export proc prepare(
  conn: pg.PgConn,
  name: Str,
  sql: Str,
  types: List[Int] = [],
) -> Result[StatementOutcome, pg.PgError] {
  check_name(name)
  let done = exchange(conn, [pg.parse_message(sql, name:, types:)?, pg.describe_message("S", name)?])?
  fail .Protocol("unexpected reply to Parse") unless [m.kind for m in done.messages[..2]] == ["1", "t"]
  fail .Protocol("unexpected reply to Parse") when done.messages.len() != 3

  let columns = described(done.messages[2])?
  let param_types = parse_parameter_types(done.messages[1].body)?
  Ok({conn: done.conn, statement: Statement(name:, param_types:, columns:)})
}

## Run a prepared statement and read at most `max_rows` rows. The rest of
## the result is dropped. Use a portal to read on.
## `cancel_after` works as in `pg.exchange`.
export proc execute(
  conn: pg.PgConn,
  statement: Statement,
  params: List[PgValue],
  max_rows: Int,
  cancel_after: Duration? = null,
) -> Result[Batch, pg.PgError] {
  check_limit(max_rows)
  check_types(statement.columns)
  let bind = bind_typed("", statement, params)?
  let done = exchange(conn, [bind, pg.describe_message("P", "")?, pg.execute_message(max_rows)?], cancel_after:)?
  bound_batch(done, max_rows)
}

# The request asks for binary, and PostgreSQL gives it. Text from another
# backend must not pass as a number: "1234" has the size of an int4.
pure result_columns(message: pg.WireMessage) -> Result[List[pg.Column], pg.PgError] {
  let columns = described(message)?
  check_types(columns)
  for column in columns {
    fail .Protocol(f"column {column.name} is not in binary format") when column.format_code != 1
  }

  columns
}

pure bound_columns(done: pg.Exchange) -> Result[List[pg.Column], pg.PgError] {
  fail .Protocol("unexpected reply to Bind") when done.messages.len() < 2 or done.messages[0].kind != "2"
  result_columns(done.messages[1])
}

pure bound_batch(done: pg.Exchange, max_rows: Int) -> Result[Batch, pg.PgError] {
  batch(done, 2, bound_columns(done)?, max_rows)
}

## Bind a statement to a named portal that `fetch` reads in steps. The
## connection must be in a transaction, because a portal ends with one.
export proc open_portal(
  conn: pg.PgConn,
  statement: Statement,
  name: Str,
  params: List[PgValue],
) -> Result[PortalOutcome, pg.PgError] {
  check_name(name)
  check_types(statement.columns)
  fail .Protocol("a portal needs an open transaction") when conn.transaction_status != .InTransaction

  let done = exchange(conn, [bind_typed(name, statement, params)?, pg.describe_message("P", name)?])?
  Ok({conn: done.conn, portal: Portal(name:, columns: bound_columns(done)?)})
}

## Read at most `max_rows` further rows from a portal. Describe is repeated
## because the name may by now belong to a portal with other columns.
export proc fetch(
  conn: pg.PgConn,
  portal: Portal,
  max_rows: Int,
  cancel_after: Duration? = null,
) -> Result[Batch, pg.PgError] {
  check_limit(max_rows)
  let done = exchange(
    conn,
    [pg.describe_message("P", portal.name)?, pg.execute_message(max_rows, portal: portal.name)?],
    cancel_after:,
  )?
  fail .Protocol("missing description") when done.messages.is_empty()
  let columns = result_columns(done.messages[0])?
  fail .Protocol(f"portal {portal.name} was bound again with other columns") when columns != portal.columns
  batch(done, 1, columns, max_rows)
}

## Release a portal before its transaction ends.
export proc close_portal(conn: pg.PgConn, portal: Portal) -> Result[pg.PgConn, pg.PgError] {
  close_named(conn, "P", portal.name)
}

## Release a prepared statement and the portals made from it.
export proc close_statement(conn: pg.PgConn, statement: Statement) -> Result[pg.PgConn, pg.PgError] {
  close_named(conn, "S", statement.name)
}

proc close_named(conn: pg.PgConn, kind: Str, name: Str) -> Result[pg.PgConn, pg.PgError] {
  let done = exchange(conn, [pg.close_message(kind, name)?])?
  fail .Protocol("unexpected reply to Close") unless [m.kind for m in done.messages] == ["3"]
  Ok(done.conn)
}

## Ask the server for the current transaction status.
export proc refresh(conn: pg.PgConn) -> Result[pg.PgConn, pg.PgError] {
  Ok(exchange(conn, [])?.conn)
}
