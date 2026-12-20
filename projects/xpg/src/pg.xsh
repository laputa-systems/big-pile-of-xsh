##! XSH PostgreSQL wire-protocol client library.
##! Native XSH client for the PostgreSQL frontend/backend protocol
##! (protocol version 3.0). L1 slice: startup handshake without
##! authentication, simple Query, text-format results, error
##! propagation, and clean Terminate.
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
  Server(severity: Str, code: Str, message: Str) |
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

## PgConn (public).
export type PgConn = {
  sock: TcpConnection,
  host: Str,
  port: Int,
  user: Str,
  database: Str,
  transaction_status: Str,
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

## The protocol version this client speaks.
export const PROTOCOL_MAJOR = 3

## The protocol minor version this client speaks.
export const PROTOCOL_MINOR = 0

## The loopback host used by the built-in test harness.
export const LOOPBACK_HOST = "127.0.0.1"

## The default PostgreSQL port, used only as a fallback in tests.
export const DEFAULT_PORT = 5432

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
  match bytes.from_ints([value]) {
    Ok(v) => return Ok(v)
    Err(_) => return Err(PgError.Protocol(message: f"byte value out of range: {value}"))
  }
}

## zero_byte (public).
export pure zero_byte() -> Result[Bytes, PgError] {
  return one_byte(0)
}

## utf8_of (public).
export pure utf8_of(data: Bytes) -> Result[Str, PgError] {
  match data.utf8() {
    Ok(text) => return Ok(text)
    Err(_) => return Err(PgError.Protocol(message: "bytes are not valid UTF-8"))
  }
}

## text_bytes (public).
export pure text_bytes(text: Str) -> Result[Bytes, PgError] {
  return Ok(bytes.from_text(text))
}

## status_char (public).
export pure status_char(body: Bytes) -> Result[Str, PgError] {
  if body.len() < 1 {
    return Err(PgError.Protocol(message: "ReadyForQuery body is empty"))
  }

  let byte_value = body.byte_at(0) ?? -1
  if byte_value < 0 {
    return Err(PgError.Protocol(message: "ReadyForQuery status byte is missing"))
  }

  return utf8_of(one_byte(byte_value)?)
}

## i32_bytes (public).
export pure i32_bytes(value: Int) -> Result[Bytes, PgError] {
  if value < 0 or value > 4294967295 {
    return Err(PgError.Protocol(message: f"i32 value out of range: {value}"))
  }

  match bytes.pack_be(value, 4) {
    Ok(v) => return Ok(v)
    Err(_) => return Err(PgError.Protocol(message: f"could not pack i32 {value}"))
  }
}

## i16_bytes (public).
export pure i16_bytes(value: Int) -> Result[Bytes, PgError] {
  if value < 0 or value > 65535 {
    return Err(PgError.Protocol(message: f"i16 value out of range: {value}"))
  }

  match bytes.pack_be(value, 2) {
    Ok(v) => return Ok(v)
    Err(_) => return Err(PgError.Protocol(message: f"could not pack i16 {value}"))
  }
}

## be32_at (public).
export pure be32_at(data: Bytes, offset: Int) -> Result[Int, PgError] {
  if offset < 0 or offset + 4 > data.len() {
    return Err(PgError.Protocol(message: f"i32 read past end of {data.len()} bytes at offset {offset}"))
  }

  match bytes.unpack_be(data, 4, offset: offset) {
    Ok(v) => return Ok(v)
    Err(_) => return Err(PgError.Protocol(message: f"could not unpack i32 at offset {offset}"))
  }
}

## be16_at (public).
export pure be16_at(data: Bytes, offset: Int) -> Result[Int, PgError] {
  if offset < 0 or offset + 2 > data.len() {
    return Err(PgError.Protocol(message: f"i16 read past end of {data.len()} bytes at offset {offset}"))
  }

  match bytes.unpack_be(data, 2, offset: offset) {
    Ok(v) => return Ok(v)
    Err(_) => return Err(PgError.Protocol(message: f"could not unpack i16 at offset {offset}"))
  }
}

## be32_signed_at (public).
export pure be32_signed_at(data: Bytes, offset: Int) -> Result[Int, PgError] {
  let v = be32_at(data, offset)?
  if v >= 2147483648 {
    return Ok(v - 4294967296)
  }

  return Ok(v)
}

## be16_signed_at (public).
export pure be16_signed_at(data: Bytes, offset: Int) -> Result[Int, PgError] {
  let v = be16_at(data, offset)?
  if v >= 32768 {
    return Ok(v - 65536)
  }

  return Ok(v)
}

## cstr_at (public).
export pure cstr_at(data: Bytes, offset: Int) -> Result[CstrResult, PgError] {
  if offset < 0 or offset > data.len() {
    return Err(PgError.Protocol(message: f"cstr offset {offset} out of range for {data.len()} bytes"))
  }

  var i = offset
  while i < data.len() {
    match data.byte_at(i) {
      null => return Err(PgError.Protocol(message: "cstr scan past end"))
      0 => {
        match data.slice(offset, i - offset).utf8() {
          Ok(text) => return Ok({value: text, next: i + 1})
          Err(_) => return Err(PgError.Protocol(message: "cstr is not valid UTF-8"))
        }
      }
      other => i += 1
    }
  }

  return Err(PgError.Protocol(message: "unterminated cstr"))
}

## framed_message (public).
export pure framed_message(kind: Str, payload: Bytes) -> Result[Bytes, PgError] {
  let len = payload.len() + 4
  let len_bytes = i32_bytes(len)?
  let first = kind.byte_at(0) ?? -1
  if first < 0 {
    return Err(PgError.Protocol(message: "message kind is empty"))
  }

  return Ok(bytes.concat([one_byte(first)?, len_bytes, payload]))
}

## startup_message (public).
export pure startup_message(user: Str, database: Str) -> Result[Bytes, PgError] {
  var parts: List[Bytes] = []
  parts += [i32_bytes(196608)?]
  parts += [text_bytes("user")?, text_bytes(user)?, zero_byte()?]
  parts += [text_bytes("database")?, text_bytes(database)?, zero_byte()?]
  parts += [zero_byte()?]
  let payload = bytes.concat(parts)
  let length = i32_bytes(payload.len() + 4)?
  return Ok(bytes.concat([length, payload]))
}

## query_message (public).
export pure query_message(sql: Str) -> Result[Bytes, PgError] {
  return framed_message("Q", bytes.concat([text_bytes(sql)?, zero_byte()?]))
}

## terminate_message (public).
export pure terminate_message() -> Result[Bytes, PgError] {
  return framed_message("X", b"")
}

## parse_backend_key_data (public).
export pure parse_backend_key_data(body: Bytes) -> Result[KeyData, PgError] {
  let pid = be32_signed_at(body, 0)?
  let key = be32_signed_at(body, 4)?
  return Ok({pid: pid, key: key})
}

## parse_error_response (public).
export pure parse_error_response(body: Bytes) -> Result[PgError, PgError] {
  var severity = ""
  var code = ""
  var message = ""
  var offset = 0
  while offset < body.len() {
    let field = body.byte_at(offset) ?? -1
    if field == 0 {
      break
    }

    let parsed = cstr_at(body, offset + 1)?
    match field {
      83 => severity = parsed.value
      67 => code = parsed.value
      77 => message = parsed.value
      else => {}
    }

    offset = parsed.next
  }

  if message.is_empty() {
    message = "(no message)"
  }

  return Ok(PgError.Server(severity: severity, code: code, message: message))
}

## parse_row_description (public).
export pure parse_row_description(body: Bytes) -> Result[List[Column], PgError] {
  let count = be16_signed_at(body, 0)?
  if count < 0 {
    return Err(PgError.Protocol(message: f"negative field count {count}"))
  }

  var offset = 2
  var columns: List[Column] = []
  var i = 0
  while i < count {
    let name_parsed = cstr_at(body, offset)?
    let table_oid = be32_at(body, name_parsed.next)?
    let attr_num = be16_signed_at(body, name_parsed.next + 4)?
    let type_oid = be32_at(body, name_parsed.next + 6)?
    let type_size = be16_signed_at(body, name_parsed.next + 10)?
    let type_modifier = be32_signed_at(body, name_parsed.next + 12)?
    let format_code = be16_signed_at(body, name_parsed.next + 16)?
    columns += [
      {
        name: name_parsed.value,
        table_oid: table_oid,
        attr_num: attr_num,
        type_oid: type_oid,
        type_size: type_size,
        type_modifier: type_modifier,
        format_code: format_code,
      },
    ]
    offset = name_parsed.next + 18
    i += 1
  }

  return Ok(columns)
}

## parse_data_row (public).
export pure parse_data_row(body: Bytes, column_count: Int) -> Result[Row, PgError] {
  let count = be16_signed_at(body, 0)?
  if count != column_count {
    return Err(
      PgError.Protocol(message: f"DataRow field count {count} does not match RowDescription count {column_count}"),
    )
  }

  var offset = 2
  var row: Row = []
  var i = 0
  while i < count {
    let length = be32_signed_at(body, offset)?
    offset += 4
    if length < 0 {
      row += [null]
    } else {
      if offset + length > body.len() {
        return Err(PgError.Protocol(message: "DataRow field overruns message body"))
      }

      match body.slice(offset, length).utf8() {
        Ok(text) => row += [text]
        Err(_) => return Err(PgError.Protocol(message: "DataRow field is not valid UTF-8"))
      }

      offset += length
    }

    i += 1
  }

  return Ok(row)
}

## parse_parameter_status (public).
export pure parse_parameter_status(body: Bytes) -> Result[ParamStatus, PgError] {
  let name_parsed = cstr_at(body, 0)?
  let value_parsed = cstr_at(body, name_parsed.next)?
  return Ok({name: name_parsed.value, value: value_parsed.value})
}

## parse_authentication (public).
export pure parse_authentication(body: Bytes) -> Result[Str, PgError] {
  let code = be32_signed_at(body, 0)?
  if code == 0 {
    return Ok("ok")
  }

  if code == 3 {
    return Err(PgError.Auth(message: "server requested cleartext password; L1 supports no-password connections only"))
  }

  if code == 5 {
    return Err(PgError.Auth(message: "server requested MD5 password; L1 supports no-password connections only"))
  }

  if code == 10 {
    return Err(PgError.Auth(message: "server requested SASL/SCRAM; L1 does not implement SCRAM"))
  }

  if code == 11 {
    return Err(PgError.Auth(message: "server requested SASL continue; L1 does not implement SCRAM"))
  }

  if code == 12 {
    return Err(PgError.Auth(message: "server requested SASL final; L1 does not implement SCRAM"))
  }

  return Err(PgError.Auth(message: f"unsupported authentication request code {code}"))
}

## text_to_bool (public).
export pure text_to_bool(text: Str) -> Result[Bool, PgError] {
  if text == "t" or text == "true" or text == "TRUE" or text == "True" or text == "1" or text == "yes" or text == "on" {
    return Ok(true)
  }

  if text == "f" or text == "false" or text == "FALSE" or text == "False" or text == "0" or text == "no" or text == "off" {
    return Ok(false)
  }

  return Err(PgError.Protocol(message: f"not a bool text: {text}"))
}

## text_to_int (public).
export pure text_to_int(text: Str) -> Result[Int, PgError] {
  match text.parse_int() {
    Ok(v) => return Ok(v)
    Err(_) => return Err(PgError.Protocol(message: f"not an int text: {text}"))
  }
}

## text_to_float (public).
export pure text_to_float(text: Str) -> Result[Float, PgError] {
  match text.parse_float() {
    Ok(v) => return Ok(v)
    Err(_) => return Err(PgError.Protocol(message: f"not a float text: {text}"))
  }
}

## send_all (public).
export proc send_all(conn: PgConn, data: Bytes) -> Result[Unit, PgError] {
  match conn.sock.send(data) {
    Ok(_) => return Ok(())
    Err(e) => return Err(PgError.Io(message: f"send failed: {e.message}"))
  }
}

## recv_exact (public).
export proc recv_exact(conn: PgConn, want: Int) -> Result[Bytes, PgError] {
  var buffer = b""
  while buffer.len() < want {
    match conn.sock.recv(want - buffer.len()) {
      Ok(chunk) => {
        if chunk.is_empty() {
          return Err(PgError.Io(message: f"connection closed while reading {want} bytes (got {buffer.len()})"))
        }

        buffer = bytes.concat([buffer, chunk])
      }
      Err(e) => return Err(PgError.Io(message: f"recv failed: {e.message}"))
    }
  }

  return Ok(buffer)
}

## read_message (public).
export proc read_message(conn: PgConn) -> Result[WireMessage, PgError] {
  let head = recv_exact(conn, 5)?
  let kind_byte = head.byte_at(0) ?? -1
  if kind_byte < 0 {
    return Err(PgError.Protocol(message: "message header is empty"))
  }

  let length = be32_signed_at(head, 1)?
  if length < 4 {
    return Err(PgError.Protocol(message: f"message length {length} is below minimum 4"))
  }

  if length - 4 > 16777216 {
    return Err(PgError.Protocol(message: f"message length {length} exceeds 16 MiB guard"))
  }

  let body = recv_exact(conn, length - 4)?
  return Ok({kind: utf8_of(one_byte(kind_byte)?)?, body: body})
}

## connect (public).
export proc connect(host: Str, port: Int, user: Str, database: Str) -> Result[PgConn, PgError] {
  let connect_result = net.connect(host, port)
  let sock = match connect_result {
    Ok(v) => v,
    Err(e) => {
      return Err(PgError.Io(message: f"connect to {host}:{port} failed: {e.message}"))
    },
  }
  var conn: PgConn = {
    sock: sock,
    host: host,
    port: port,
    user: user,
    database: database,
    transaction_status: "I",
    backend_pid: 0,
    backend_key: 0,
    closed: false,
  }
  send_all(conn, startup_message(user, database)?)?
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
      else => return Err(PgError.Protocol(message: f"unexpected message {msg.kind} during startup"))
    }
  }
}

## query (public).
export proc query(conn: PgConn, sql: Str) -> Result[QueryOutcome, PgError] {
  if conn.closed {
    return Err(PgError.Closed(message: "connection is closed"))
  }

  var working = conn
  send_all(working, query_message(sql)?)?
  var columns: List[Column] = []
  var rows: List[Row] = []
  var command_tag = ""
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
        command_tag = tag_parsed.value
      }
      "E" => {
        let pending_error = parse_error_response(msg.body)?
        # The server still sends ReadyForQuery after an ErrorResponse.
        # Drain it so the next query starts from a clean state.
        let drain = read_message(working)?
        if drain.kind == "Z" {
          working.transaction_status = status_char(drain.body)?
        }

        return Err(pending_error)
      }
      "R" => {
        match parse_authentication(msg.body) {
          Ok(_) => {}
          Err(e) => return Err(e)
        }
      }
      "I" => {}
      "Z" => {
        working.transaction_status = status_char(msg.body)?
        return Ok({conn: working, result: {command_tag: command_tag, columns: columns, rows: rows}})
      }
      "N" => {}
      "S" => {}
      "G" => return Err(PgError.Protocol(message: "unexpected CopyIn response to simple Query"))
      "H" => return Err(PgError.Protocol(message: "unexpected CopyOut response to simple Query"))
      else => return Err(PgError.Protocol(message: f"unexpected message {msg.kind} during query"))
    }
  }
}

## close (public).
export proc close(conn: PgConn) -> Result[PgConn, PgError] {
  if conn.closed {
    return Err(PgError.Closed(message: "connection already closed"))
  }

  var working = conn
  working.closed = true
  let termination = terminate_message()?
  match working.sock.send(termination) {
    Ok(_) => {}
    Err(_) => {}
  }

  match working.sock.close() {
    Ok(_) => return Ok(working)
    Err(e) => return Err(PgError.Io(message: f"close failed: {e.message}"))
  }
}
