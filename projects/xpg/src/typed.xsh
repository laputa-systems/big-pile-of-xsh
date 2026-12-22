##! Named prepared statements, typed binary values and bounded portals.
##!
##! Every operation sends one group of messages ending in Sync and reads
##! through the matching ReadyForQuery, also after a server error, a COPY
##! request or a row the client cannot decode. The connection therefore
##! stays usable after any `PgError.Server` or `PgError.Protocol` that is
##! not a broken frame. An error does not carry the new connection record,
##! so call `refresh` to learn the transaction status after one.

use src.pg

## One value, sent and received in binary format.
export enum PgValue {
    SqlNull,
    Boolean(Bool),
    Int2(Int),
    Int4(Int),
    Int8(Int),
    Float8(Float),
    Text(Str),
    Bytea(Bytes),
    Numeric(Str),
}

## A statement the server holds until `close_statement` or disconnect.
export type Statement = {name: Str, param_types: List[Int], columns: List[pg.Column]}

## A bound statement. It ends with its transaction.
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

## Bytes of backend messages one operation may keep.
export const MAX_REPLY = 67108864

const MAX_BIND = 16777216

# PostgreSQL truncates longer names, so two of them could collide.
const MAX_NAME = 63

const MAX_INTEGER_DIGITS = 131072

const MAX_SCALE = 16383

type Exchange = {conn: pg.PgConn, messages: List[pg.WireMessage]}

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
  oid in [
    pg.OID_BOOL,
    OID_INT2,
    pg.OID_INT4,
    pg.OID_INT8,
    pg.OID_FLOAT8,
    pg.OID_TEXT,
    OID_VARCHAR,
    OID_BYTEA,
    OID_NUMERIC,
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
    Float8(number) => {
      if oid == pg.OID_FLOAT8 {
        if let Ok(data) = bytes.pack_float(number, "binary64", "big") { return Ok(data) }
      }
    }
    Text(text) => {
      if oid == pg.OID_TEXT or oid == OID_VARCHAR {
        fail .Protocol("NUL in text parameter") when "\0" in text
        return Ok(pg.text_bytes(text)?)
      }
    }
    Bytea(data) => return Ok(data) when oid == OID_BYTEA
    Numeric(text) => return Ok(encode_numeric(text)?) when oid == OID_NUMERIC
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

  if oid == pg.OID_FLOAT8 {
    fail .Protocol(f"expected 8 bytes, got {data.len()}") when data.len() != 8
    if let Ok(number) = bytes.unpack_float(data, 0, "binary64", "big") { return Ok(Float8(number)) }
  }

  return Ok(Text(pg.utf8_of(data)?)) when oid == pg.OID_TEXT or oid == OID_VARCHAR
  return Ok(Bytea(data)) when oid == OID_BYTEA
  return Ok(Numeric(decode_numeric(data)?)) when oid == OID_NUMERIC

  fail .Protocol(f"unsupported type {oid}")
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

# Send one group and read through ReadyForQuery. The first failure wins,
# whether the server or this client found it.
proc exchange(conn: pg.PgConn, frames: List[Bytes]) -> Result[Exchange, pg.PgError] {
  fail .Closed("connection is closed") when conn.closed

  let sync = pg.sync_message()?
  pg.send_all(conn, bytes.concat([@frames, sync]))
  var working = conn
  var messages: List[pg.WireMessage] = []
  var held = 0
  var failure: pg.PgError? = null
  loop {
    let received = pg.read_message(working)
    let msg = received ?? { |lost| return Err(failure ?? lost) }
    match msg.kind {
      "N" | "S" | "A" => {}
      "E" => failure = failure ?? pg.parse_error_response(msg.body)?
      "Z" => {
        working.transaction_status = pg.status_char(msg.body)?
        if let error = failure { return Err(error) }

        return Ok(Exchange(conn: working, messages:))
      }
      "G" => {
        # The server ignored the Sync above and waits for data.
        failure = failure ?? pg.PgError.Protocol("COPY is not supported")
        let refusal = pg.framed_message("f", b"COPY is not supported\0")?
        pg.send_all(working, bytes.concat([refusal, sync]))
      }
      "H" => failure = failure ?? pg.PgError.Protocol("COPY is not supported")
      else => {
        held += msg.body.len()
        if held > MAX_REPLY { failure = failure ?? pg.PgError.Protocol("reply exceeds 64 MiB guard") }

        if failure == null { messages += [msg] } else { messages = [] }
      }
    }
  }
}

# Columns from RowDescription or NoData.
pure described(message: pg.WireMessage) -> Result[List[pg.Column], pg.PgError] {
  return Ok([]) when message.kind == "n"
  fail .Protocol("missing description") when message.kind != "T"
  pg.parse_row_description(message.body)
}

pure typed_row(body: Bytes, columns: List[pg.Column]) -> Result[List[PgValue], pg.PgError] {
  fail .Protocol("DataRow field count mismatch") when pg.be16_at(body, 0)? != columns.len()
  var offset = 2
  let row: List[PgValue] = collect {
    for column in columns {
      let length = pg.be32_signed_at(body, offset)?
      offset += 4
      if length == -1 {
        yield SqlNull
      } else {
        fail .Protocol("invalid DataRow length") when length < 0 or offset + length > body.len()
        yield decode_value(column.type_oid, body.slice(offset, length))?
        offset += length
      }
    }
  }
  fail .Protocol("trailing DataRow bytes") when offset != body.len()
  row
}

pure batch(done: Exchange, start: Int, columns: List[pg.Column], max_rows: Int) -> Result[Batch, pg.PgError] {
  let last = done.messages.len() - 1
  fail .Protocol("missing Execute completion") when last < start
  fail .Protocol("server exceeded Execute row limit") when last - start > max_rows
  let rows: List[List[PgValue]] = collect {
    for i in range(start, last) {
      fail .Protocol("unexpected message among rows") when done.messages[i].kind != "D"
      yield typed_row(done.messages[i].body, columns)?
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
export proc execute(
  conn: pg.PgConn,
  statement: Statement,
  params: List[PgValue],
  max_rows: Int,
) -> Result[Batch, pg.PgError] {
  check_limit(max_rows)
  check_types(statement.columns)
  let bind = bind_typed("", statement, params)?
  let done = exchange(conn, [bind, pg.describe_message("P", "")?, pg.execute_message(max_rows)?])?
  bound_batch(done, max_rows)
}

pure bound_columns(done: Exchange) -> Result[List[pg.Column], pg.PgError] {
  fail .Protocol("unexpected reply to Bind") when done.messages.len() < 2 or done.messages[0].kind != "2"
  let columns = described(done.messages[1])?
  check_types(columns)
  columns
}

pure bound_batch(done: Exchange, max_rows: Int) -> Result[Batch, pg.PgError] {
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

## Read at most `max_rows` further rows from a portal.
export proc fetch(conn: pg.PgConn, portal: Portal, max_rows: Int) -> Result[Batch, pg.PgError] {
  check_limit(max_rows)
  let done = exchange(conn, [pg.execute_message(max_rows, portal: portal.name)?])?
  batch(done, 0, portal.columns, max_rows)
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
