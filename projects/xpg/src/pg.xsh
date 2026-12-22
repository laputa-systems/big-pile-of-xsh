##! XSH PostgreSQL wire-protocol client library.
##! Native XSH client for the PostgreSQL frontend/backend protocol
##! (protocol version 3.0). L1 slice: startup handshake without
##! authentication, simple Query, text-format results, error
##! propagation, and clean Terminate. L2 slice: one bounded unnamed
##! extended query (Parse, Bind, Describe portal, Execute, Sync)
##! with nullable UTF-8 text parameters.
##!
##! The wire codec is byte-level and does not depend on a live
##! server. `PgError` is the only error family this module raises;
##! transport failures from `net` are translated at the boundary.
##! `PgConn` is an owned wrapper around a `TcpConnection`; the scope
##! that receives a connection closes it, and a second `close`
##! reports `Closed` rather than silently succeeding.
##!
##! Authentication: only `AuthenticationOk` (no password) is
##! accepted in L1. Cleartext, MD5, SASL/SCRAM, GSS and SSPI
##! requests fail with `PgError.Auth` and close the connection.
##! TLS is not negotiated in L1: the client sends no SSLRequest,
##! so a server that requires TLS refuses the connection.
##!
##! Effects are declared per-procedure. `pure` helpers build and
##! parse frames without I/O; `proc` helpers do socket I/O.

## PostgreSQL client errors.
export error PgError =
  Protocol(message: Str) |
  Server(severity: Str, code: Str, message: Str, detail: Str?, hint: Str?, position: Int?, schema: Str?, table: Str?, column: Str?, data_type: Str?, constraint: Str?) |
  Io(message: Str) |
  Auth(message: Str) |
  Closed(message: Str)

## Column (public).
export type Column = {
  name: Str,
  table_oid: Int,
  attr_num: Int,
  type_oid: Int,
  type_size: Int,
  type_modifier: Int,
  format_code: Int,
}

## Row (public).
export type Row = List[Str?]

## QueryResult (public).
export type QueryResult = {command_tag: Str, columns: List[Column], rows: List[Row]}

## State reported by the most recent successful ReadyForQuery exchange.
export enum TransactionStatus { Idle, InTransaction, FailedTransaction }

## PgConn (public).
export type PgConn = {
  sock: TcpConnection,
  host: Str,
  port: Int,
  user: Str,
  database: Str,
  transaction_status: TransactionStatus,
  backend_pid: Int,
  backend_key: Int,
  closed: Bool,
}

## CstrResult (public).
export type CstrResult = {value: Str, next: Int}

## KeyData (public).
export type KeyData = {pid: Int, key: Int}

## ParamStatus (public).
export type ParamStatus = {name: Str, value: Str}

## WireMessage (public).
export type WireMessage = {kind: Str, body: Bytes}

## QueryOutcome (public).
export type QueryOutcome = {conn: PgConn, result: QueryResult}

## Bounded extended-query outcome. `suspended` is true when Execute hit
## `max_rows` and the server replied PortalSuspended instead of CommandComplete.
export type ExtendedOutcome = {conn: PgConn, result: QueryResult, suspended: Bool}

## The protocol version this client speaks.
export const PROTOCOL_MAJOR = 3

## The protocol minor version this client speaks.
export const PROTOCOL_MINOR = 0

## The loopback host used by the built-in test harness.
export const LOOPBACK_HOST = "127.0.0.1"

## The default PostgreSQL port, used only as a fallback in tests.
export const DEFAULT_PORT = 5432

## Upper bound on rows requested from one bounded extended query.
export const MAX_EXTENDED_ROWS = 1024

const MAX_BODY = 16777216

## The int4 Oid for `int4`.
export const OID_INT4 = 23

## The int8 Oid for `int8`.
export const OID_INT8 = 20

## The bool Oid.
export const OID_BOOL = 16

## The text Oid.
export const OID_TEXT = 25

## The float8 Oid.
export const OID_FLOAT8 = 701

## The float4 Oid.
export const OID_FLOAT4 = 700

## one_byte (public).
export pure one_byte(value: Int) -> Result[Bytes, PgError] {
  if let Ok(v) = bytes.from_ints([value]) {
    return Ok(v)
  } else {
    fail .Protocol(f"byte value out of range: {value}")
  }
}

## zero_byte (public).
export pure zero_byte() -> Result[Bytes, PgError] {
  one_byte(0)
}

## utf8_of (public).
export pure utf8_of(data: Bytes) -> Result[Str, PgError] {
  if let Ok(text) = data.utf8() {
    return Ok(text)
  } else {
    fail .Protocol("bytes are not valid UTF-8")
  }
}

## text_bytes (public).
export pure text_bytes(text: Str) -> Result[Bytes, PgError] {
  bytes.from_text(text)
}

## Parse the single transaction-status byte of ReadyForQuery.
export pure status_char(body: Bytes) -> Result[TransactionStatus, PgError] {
  return Ok(Idle) when body == b"I"
  return Ok(InTransaction) when body == b"T"
  return Ok(FailedTransaction) when body == b"E"
  fail .Protocol("invalid ReadyForQuery status")
}

## i32_bytes (public).
export pure i32_bytes(value: Int) -> Result[Bytes, PgError] {
  if value < 0 or value > 4294967295 {
    fail .Protocol(f"i32 value out of range: {value}")
  }

  if let Ok(v) = bytes.pack_be(value, 4) {
    return Ok(v)
  } else {
    fail .Protocol(f"could not pack i32 {value}")
  }
}

## Signed Int32 wire bytes (two's complement), for -1 NULL lengths.
export pure i32_signed_bytes(value: Int) -> Result[Bytes, PgError] {
  if let Ok(v) = bytes.pack_signed(value, 4, "big") {
    Ok(v)
  } else {
    fail .Protocol(f"signed i32 value out of range: {value}")
  }
}

## i16_bytes (public).
export pure i16_bytes(value: Int) -> Result[Bytes, PgError] {
  if value < 0 or value > 65535 {
    fail .Protocol(f"i16 value out of range: {value}")
  }

  if let Ok(v) = bytes.pack_be(value, 2) {
    return Ok(v)
  } else {
    fail .Protocol(f"could not pack i16 {value}")
  }
}

## be32_at (public).
export pure be32_at(data: Bytes, offset: Int) -> Result[Int, PgError] {
  if offset < 0 or offset + 4 > data.len() {
    fail .Protocol(f"i32 read past end of {data.len()} bytes at offset {offset}")
  }

  if let Ok(v) = bytes.unpack_be(data, 4, offset:) {
    return Ok(v)
  } else {
    fail .Protocol(f"could not unpack i32 at offset {offset}")
  }
}

## be16_at (public).
export pure be16_at(data: Bytes, offset: Int) -> Result[Int, PgError] {
  if offset < 0 or offset + 2 > data.len() {
    fail .Protocol(f"i16 read past end of {data.len()} bytes at offset {offset}")
  }

  if let Ok(v) = bytes.unpack_be(data, 2, offset:) {
    return Ok(v)
  } else {
    fail .Protocol(f"could not unpack i16 at offset {offset}")
  }
}

## be32_signed_at (public).
export pure be32_signed_at(data: Bytes, offset: Int) -> Result[Int, PgError] {
  if let Ok(v) = bytes.unpack_signed(data, offset, 4, "big") {
    Ok(v)
  } else {
    fail .Protocol(f"i32 read past end of {data.len()} bytes at offset {offset}")
  }
}

## be16_signed_at (public).
export pure be16_signed_at(data: Bytes, offset: Int) -> Result[Int, PgError] {
  if let Ok(v) = bytes.unpack_signed(data, offset, 2, "big") {
    Ok(v)
  } else {
    fail .Protocol(f"i16 read past end of {data.len()} bytes at offset {offset}")
  }
}

## cstr_at (public).
export pure cstr_at(data: Bytes, offset: Int) -> Result[CstrResult, PgError] {
  if offset < 0 or offset > data.len() {
    fail .Protocol(f"cstr offset {offset} out of range for {data.len()} bytes")
  }

  var i = offset
  while i < data.len() {
    match data.byte_at(i) {
      null => fail .Protocol("cstr scan past end")
      0 => {
        if let Ok(text) = data.slice(offset, i - offset).utf8() {
          return Ok({value: text, next: i + 1})
        } else {
          fail .Protocol("cstr is not valid UTF-8")
        }
      }
      else => i += 1
    }
  }

  Err(.Protocol("unterminated cstr"))
}

## framed_message (public).
export pure framed_message(kind: Str, payload: Bytes) -> Result[Bytes, PgError] {
  let len = payload.len() + 4
  let len_bytes = i32_bytes(len)?
  let first = kind.byte_at(0) ?? -1
  fail .Protocol("message kind is empty") when first < 0

  bytes.concat([one_byte(first)?, len_bytes, payload])
}

## startup_message (public).
export pure startup_message(user: Str, database: Str) -> Result[Bytes, PgError] {
  var parts = []
  parts += [i32_bytes(196608)?]
  parts += [text_bytes("user")?, zero_byte()?, text_bytes(user)?, zero_byte()?]
  parts += [text_bytes("database")?, zero_byte()?, text_bytes(database)?, zero_byte()?]
  parts += [zero_byte()?]
  let payload = bytes.concat(parts)
  let length = i32_bytes(payload.len() + 4)?
  bytes.concat([length, payload])
}

## query_message (public).
export pure query_message(sql: Str) -> Result[Bytes, PgError] {
  framed_message("Q", bytes.concat([text_bytes(sql)?, zero_byte()?]))
}

## Parse message. The server infers the type of a parameter whose type is 0
## or missing.
export pure parse_message(sql: Str, name = "", types: List[Int] = []) -> Result[Bytes, PgError] {
  fail .Protocol("NUL in query text") when "\0" in sql
  fail .Protocol("Parse exceeds 16 MiB guard") when sql.byte_len() + name.byte_len() + 4 * types.len() > MAX_BODY - 4
  let head = [text_bytes(name)?, zero_byte()?, text_bytes(sql)?, zero_byte()?, i16_bytes(types.len())?]
  let payload = bytes.concat(head + [i32_bytes(oid)? for oid in types])
  framed_message("P", payload)
}

## Bind message for the unnamed portal and statement. All parameters and
## result columns use text format; null entries are wire NULLs (-1 length).
export pure bind_message(params: List[Str?]) -> Result[Bytes, PgError] {
  fail .Protocol("too many Bind parameters") when params.len() > 65535
  var remaining = MAX_BODY - 8 - 4 * params.len()
  for param in params {
    if let value = param {
      fail .Protocol("Bind exceeds 16 MiB guard") when value.byte_len() > remaining
      fail .Protocol("NUL in text parameter") when "\0" in value
      remaining = remaining - value.byte_len()
    }
  }

  let parts = collect {
    yield @[zero_byte()?, zero_byte()?]
    yield @[i16_bytes(0)?, i16_bytes(params.len())?]
    for param in params {
      if let text = param {
        let encoded = text_bytes(text)?
        yield @[i32_signed_bytes(encoded.len())?, encoded]
      } else {
        yield i32_signed_bytes(-1)?
      }
    }

    yield i16_bytes(0)?
  }
  framed_message("B", bytes.concat(parts))
}

## Describe message for the unnamed portal.
export pure describe_portal_message() -> Result[Bytes, PgError] {
  describe_message("P", "")
}

## Describe message for a portal ("P") or a statement ("S").
export pure describe_message(kind: Str, name: Str) -> Result[Bytes, PgError] {
  framed_message("D", text_bytes(f"{kind}{name}\0")?)
}

## Close message for a portal ("P") or a statement ("S").
export pure close_message(kind: Str, name: Str) -> Result[Bytes, PgError] {
  framed_message("C", text_bytes(f"{kind}{name}\0")?)
}

## Execute message with a maximum row count.
export pure execute_message(max_rows: Int, portal = "") -> Result[Bytes, PgError] {
  if max_rows < 0 or max_rows > 2147483647 {
    fail .Protocol(f"Execute max_rows out of range: {max_rows}")
  }

  framed_message("E", bytes.concat([text_bytes(portal)?, zero_byte()?, i32_bytes(max_rows)?]))
}

## Sync message (empty body).
export pure sync_message() -> Result[Bytes, PgError] {
  framed_message("S", b"")
}

## terminate_message (public).
export pure terminate_message() -> Result[Bytes, PgError] {
  framed_message("X", b"")
}

## parse_backend_key_data (public).
export pure parse_backend_key_data(body: Bytes) -> Result[KeyData, PgError] {
  let pid = be32_signed_at(body, 0)?
  let key = be32_signed_at(body, 4)?
  Ok({pid: pid, key: key})
}

## parse_error_response (public).
export pure parse_error_response(body: Bytes) -> Result[PgError, PgError] {
  var severity = ""
  var code = ""
  var message = ""
  var detail = null
  var hint = null
  var position = null
  var schema = null
  var table = null
  var column = null
  var data_type = null
  var constraint = null
  var offset = 0
  while offset < body.len() {
    let field = body.byte_at(offset) ?? -1
    break when field == 0

    let parsed = cstr_at(body, offset + 1)?
    match field {
      83 => severity = parsed.value
      67 => code = parsed.value
      77 => message = parsed.value
      68 => detail = parsed.value
      72 => hint = parsed.value
      80 => position = text_to_int(parsed.value)?
      115 => schema = parsed.value
      116 => table = parsed.value
      99 => column = parsed.value
      100 => data_type = parsed.value
      110 => constraint = parsed.value
      else => {}
    }

    offset = parsed.next
  }

  if message.is_empty() {
    message = "(no message)"
  }

  Ok(
    .Server(
      severity:,
      code:,
      message:,
      detail:,
      hint:,
      position:,
      schema:,
      table:,
      column:,
      data_type:,
      constraint:,
    ),
  )
}

## parse_row_description (public).
export pure parse_row_description(body: Bytes) -> Result[List[Column], PgError] {
  let count = be16_signed_at(body, 0)?
  fail .Protocol(f"negative field count {count}") when count < 0

  var offset = 2
  var i = 0
  let columns: List[Column] = collect {
    while i < count {
      let name_parsed = cstr_at(body, offset)?
      let table_oid = be32_at(body, name_parsed.next)?
      let attr_num = be16_signed_at(body, name_parsed.next + 4)?
      let type_oid = be32_at(body, name_parsed.next + 6)?
      let type_size = be16_signed_at(body, name_parsed.next + 10)?
      let type_modifier = be32_signed_at(body, name_parsed.next + 12)?
      let format_code = be16_signed_at(body, name_parsed.next + 16)?
      yield {
        name: name_parsed.value,
        table_oid: table_oid,
        attr_num: attr_num,
        type_oid: type_oid,
        type_size: type_size,
        type_modifier: type_modifier,
        format_code: format_code,
      }
      offset = name_parsed.next + 18
      i += 1
    }
  }

  fail .Protocol("trailing RowDescription bytes") when offset != body.len()
  columns
}

## parse_data_row (public).
export pure parse_data_row(body: Bytes, column_count: Int) -> Result[Row, PgError] {
  let count = be16_signed_at(body, 0)?
  if count != column_count {
    fail .Protocol(f"DataRow field count {count} does not match RowDescription count {column_count}")
  }

  var offset = 2
  var i = 0
  let row: Row = collect {
    while i < count {
      let length = be32_signed_at(body, offset)?
      offset += 4
      fail .Protocol("invalid DataRow length") when length < -1
      if length == -1 {
        yield null
      } else {
        if offset + length > body.len() {
          fail .Protocol("DataRow field overruns message body")
        }

        if let Ok(text) = body.slice(offset, length).utf8() {
          yield text
        } else {
          fail .Protocol("DataRow field is not valid UTF-8")
        }

        offset += length
      }

      i += 1
    }
  }

  fail .Protocol("trailing DataRow bytes") when offset != body.len()
  Ok(row)
}

## parse_parameter_status (public).
export pure parse_parameter_status(body: Bytes) -> Result[ParamStatus, PgError] {
  let name_parsed = cstr_at(body, 0)?
  let value_parsed = cstr_at(body, name_parsed.next)?
  Ok({name: name_parsed.value, value: value_parsed.value})
}

## parse_authentication (public).
export pure parse_authentication(body: Bytes) -> Result[Str, PgError] {
  let code = be32_signed_at(body, 0)?
  return Ok("ok") when code == 0

  if code == 3 {
    fail .Auth("server requested cleartext password; L1 supports no-password connections only")
  }

  if code == 5 {
    fail .Auth("server requested MD5 password; L1 supports no-password connections only")
  }

  if code == 10 {
    fail .Auth("server requested SASL/SCRAM; L1 does not implement SCRAM")
  }

  if code == 11 {
    fail .Auth("server requested SASL continue; L1 does not implement SCRAM")
  }

  if code == 12 {
    fail .Auth("server requested SASL final; L1 does not implement SCRAM")
  }

  Err(.Auth(f"unsupported authentication request code {code}"))
}

## text_to_bool (public).
export pure text_to_bool(text: Str) -> Result[Bool, PgError] {
  if text == "t" or text == "true" or text == "TRUE" or text == "True" or text == "1" or text == "yes" or text == "on" {
    return Ok(true)
  }

  if text == "f" or text == "false" or text == "FALSE" or text == "False" or text == "0" or text == "no" or text == "off" {
    return Ok(false)
  }

  Err(.Protocol(f"not a bool text: {text}"))
}

## text_to_int (public).
export pure text_to_int(text: Str) -> Result[Int, PgError] {
  if let Ok(v) = text.parse_int() {
    return Ok(v)
  } else {
    fail .Protocol(f"not an int text: {text}")
  }
}

## text_to_float (public).
export pure text_to_float(text: Str) -> Result[Float, PgError] {
  if let Ok(v) = text.parse_float() {
    return Ok(v)
  } else {
    fail .Protocol(f"not a float text: {text}")
  }
}

## send_all (public).
export proc send_all(conn: PgConn, data: Bytes) -> Result[Unit, PgError] {
  match conn.sock.send(data) {
    Ok(_) => return Ok(())
    Err(e) => fail .Io(f"send failed: {e.message}")
  }
}

## recv_exact (public).
export proc recv_exact(conn: PgConn, want: Int) -> Result[Bytes, PgError] {
  var got = 0
  let chunks: List[Bytes] = collect {
    while got < want {
      match conn.sock.recv(want - got) {
        Ok(chunk) => {
          if chunk.is_empty() {
            fail .Io(f"connection closed while reading {want} bytes (got {got})")
          }

          yield chunk
          got += chunk.len()
        }
        Err(e) => fail .Io(f"recv failed: {e.message}")
      }
    }
  }

  bytes.concat(chunks)
}

## read_message (public).
export proc read_message(conn: PgConn) -> Result[WireMessage, PgError] {
  let head = recv_exact(conn, 5)?
  let kind_byte = head.byte_at(0) ?? -1
  fail .Protocol("message header is empty") when kind_byte < 0

  let length = be32_signed_at(head, 1)?
  fail .Protocol(f"message length {length} is below minimum 4") when length < 4

  if length - 4 > MAX_BODY {
    fail .Protocol(f"message length {length} exceeds 16 MiB guard")
  }

  let body = recv_exact(conn, length - 4)?
  Ok({kind: utf8_of(one_byte(kind_byte)?)?, body: body})
}

# Drain backend messages after ErrorResponse until ReadyForQuery. Returns
# the ReadyForQuery transaction status without changing the caller's conn.
proc drain_to_ready(conn: PgConn) -> Result[TransactionStatus, PgError] {
  loop {
    let msg = read_message(conn)?
    return status_char(msg.body) when msg.kind == "Z"
    fail .Protocol("unexpected response after server error") unless msg.kind in ["N", "S", "A"]
  }
}

## connect (public).
export proc connect(host: Str, port: Int, user: Str, database: Str) -> Result[PgConn, PgError] {
  let connect_result = net.connect(host, port)
  let sock = connect_result ?? {
    return Err(PgError.Io(f"connect to {host}:{port} failed: {.message}"))
  }
  var conn: PgConn = PgConn(
    sock:,
    host:,
    port:,
    user:,
    database:,
    transaction_status: Idle,
    backend_pid: 0,
    backend_key: 0,
    closed: false,
  )
  send_all(conn, startup_message(user, database)?)
  loop {
    let msg = read_message(conn)?
    match msg.kind {
      "R" => {
        match parse_authentication(msg.body) {
          Ok(_) => {}
          Err(e) => {
            let _ = close(conn)
            return Err(e)
          }
        }
      }
      "S" => let _ = parse_parameter_status(msg.body)?
      "K" => {
        let key = parse_backend_key_data(msg.body)?
        conn.backend_pid = key.pid
        conn.backend_key = key.key
      }
      "Z" => {
        conn.transaction_status = status_char(msg.body)?
        return Ok(conn)
      }
      "E" => {
        let server_error = parse_error_response(msg.body)?
        let _ = close(conn)
        return Err(server_error)
      }
      "N" => {}
      else => fail .Protocol(f"unexpected message {msg.kind} during startup")
    }
  }
}

## Ordered statement results and the connection after ReadyForQuery.
export type BatchOutcome = {conn: PgConn, results: List[QueryResult]}

## Run one simple-query message. Empty input returns no results.
## A server error discards earlier results and drains through ReadyForQuery.
export proc query_all(conn: PgConn, sql: Str) -> Result[BatchOutcome, PgError] {
  fail .Closed("connection is closed") when conn.closed

  var working = conn
  send_all(working, query_message(sql)?)
  var columns: List[Column] = []
  var rows: List[Row] = []
  var results: List[QueryResult] = []
  loop {
    let msg = read_message(working)?
    match msg.kind {
      "T" => columns = parse_row_description(msg.body)?
      "D" => {
        let row = parse_data_row(msg.body, columns.len())?
        rows += [row]
      }
      "C" => {
        let tag_parsed = cstr_at(msg.body, 0)?
        results += [{command_tag: tag_parsed.value, columns: columns, rows: rows}]
        columns = []
        rows = []
      }
      "E" => {
        let pending_error = parse_error_response(msg.body)?
        let _ = drain_to_ready(working)?
        return Err(pending_error)
      }
      "R" => let _ = parse_authentication(msg.body)?
      "I" => {}
      "Z" => {
        working.transaction_status = status_char(msg.body)?
        return Ok({conn: working, results: results})
      }
      "N" | "S" | "A" => {}
      "G" => fail .Protocol("unexpected CopyIn response to simple Query")
      "H" => fail .Protocol("unexpected CopyOut response to simple Query")
      else => fail .Protocol(f"unexpected message {msg.kind} during query")
    }
  }
}

## Return one result or an empty result for empty input. Multiple completed
## statements fail after execution. Use query_all to retain their results.
export proc query(conn: PgConn, sql: Str) -> Result[QueryOutcome, PgError] {
  let batch = query_all(conn, sql)?
  fail .Protocol("multiple results received, use query_all") when batch.results.len() > 1
  if batch.results.is_empty() {
    return Ok({conn: batch.conn, result: {command_tag: "", columns: [], rows: []}})
  }

  Ok({conn: batch.conn, result: batch.results[0]})
}

## Run one bounded unnamed extended query (Parse, Bind, Describe portal,
## Execute, Sync) with nullable UTF-8 text parameters. `max_rows` must be
## 1..MAX_EXTENDED_ROWS. Reaching the bound returns `suspended: true` after
## Sync; server errors drain through ReadyForQuery before returning Err.
export proc query_params(
  conn: PgConn,
  sql: Str,
  params: List[Str?],
  max_rows: Int,
) -> Result[ExtendedOutcome, PgError] {
  fail .Closed("connection is closed") when conn.closed
  if max_rows < 1 or max_rows > MAX_EXTENDED_ROWS {
    fail .Protocol(f"max_rows must be between 1 and {MAX_EXTENDED_ROWS}")
  }

  var working = conn
  let messages = [
    parse_message(sql)?,
    bind_message(params)?,
    describe_portal_message()?,
    execute_message(max_rows)?,
    sync_message()?,
  ]
  send_all(working, bytes.concat(messages))
  var columns: List[Column] = []
  var rows: List[Row] = []
  var command_tag = ""
  var suspended = false
  var complete = false
  loop {
    let msg = read_message(working)?
    if complete and msg.kind not in ["Z", "N", "S", "A", "E"] {
      fail .Protocol("unexpected response after Execute completion")
    }

    match msg.kind {
      "1" | "2" => {}
      "n" => columns = []
      "T" => columns = parse_row_description(msg.body)?
      "D" => {
        fail .Protocol("server exceeded Execute row limit") when rows.len() >= max_rows
        let row = parse_data_row(msg.body, columns.len())?
        rows += [row]
      }
      "C" => {
        let tag_parsed = cstr_at(msg.body, 0)?
        command_tag = tag_parsed.value
        complete = true
      }
      "s" => {
        fail .Protocol("invalid suspension") unless rows.len() == max_rows and msg.body.is_empty()
        suspended = true
        complete = true
      }
      "I" => complete = true
      "E" => {
        let pending_error = parse_error_response(msg.body)?
        let _ = drain_to_ready(working)?
        return Err(pending_error)
      }
      "Z" => {
        fail .Protocol("missing Execute completion") unless complete
        working.transaction_status = status_char(msg.body)?
        let result = QueryResult(command_tag:, columns:, rows:)
        return Ok(ExtendedOutcome(conn: working, result:, suspended:))
      }
      "N" | "S" | "A" => {}
      "G" => fail .Protocol("unexpected CopyIn response to extended query")
      "H" => fail .Protocol("unexpected CopyOut response to extended query")
      else => fail .Protocol(f"unexpected message {msg.kind} during extended query")
    }
  }
}

## close (public).
export proc close(conn: PgConn) -> Result[PgConn, PgError] {
  fail .Closed("connection already closed") when conn.closed

  var working = conn
  working.closed = true
  let termination = terminate_message()?
  match working.sock.send(termination) {
    Ok(_) | Err(_) => {}
  }

  match working.sock.close() {
    Ok(_) => Ok(working)
    Err(e) => Err(.Io(f"close failed: {e.message}"))
  }
}
