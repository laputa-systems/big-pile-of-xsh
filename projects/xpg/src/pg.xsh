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
##! Authentication: no password, or SCRAM-SHA-256 without channel
##! binding (`src/scram.xsh`). Cleartext, MD5, GSS and SSPI requests
##! fail with `PgError.Auth` and close the connection.
##! With `tls` the connection starts with an SSLRequest, and the
##! certificate has to match the server name. There is no fallback to
##! an unprotected connection.
##!
##! Effects are declared per-procedure. `pure` helpers build and
##! parse frames without I/O; `proc` helpers do socket I/O.

use src.scram

## PostgreSQL client errors.
export error PgError =
  Protocol(message: Str) |
  Server(severity: Str, code: Str, message: Str, detail: Str?, hint: Str?, position: Int?, schema: Str?, table: Str?, column: Str?, data_type: Str?, constraint: Str?) |
  Io(message: Str) |
  Auth(message: Str) |
  Tls(message: Str) |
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

## How to protect a connection. The certificate has to be valid for `server_name` under
## the roots of the system, or only under those in the PEM file `ca_certificate`.
export type Tls = {server_name: Str, ca_certificate: Path? = null}

## A message of the server that is no error, such as that of RAISE NOTICE.
export type Notice = {severity: Str, code: Str, message: Str, detail: Str?, hint: Str?}

## A message that a NOTIFY sent to a channel this connection listens to.
export type Notification = {pid: Int, channel: Str, payload: Str}

## A connection. `notices` and `notifications` hold what came with the last request,
## each at most MAX_NOTICES, the first ones.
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
  tls: Tls? = null,
  notices: List[Notice] = [],
  notifications: List[Notification] = [],
}

## Notices and notifications kept for one request. Later ones are dropped.
export const MAX_NOTICES = 256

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

## Bytes of backend messages one request may keep. Each message counts with
## `MESSAGE_COST` bytes more than its body, so that empty rows count too.
export const MAX_REPLY = 67108864

const MESSAGE_COST = 256

# Codes sent in place of a protocol version.
const CANCEL_CODE = 80877102

const TLS_CODE = 80877103

# Bound on each step that starts TLS.
const TLS_TIMEOUT = 10s

const MECHANISM = "SCRAM-SHA-256"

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
  cstr_with(data, offset, false)
}

pure cstr_with(data: Bytes, offset: Int, lossy: Bool) -> Result[CstrResult, PgError] {
  if offset < 0 or offset > data.len() {
    fail .Protocol(f"cstr offset {offset} out of range for {data.len()} bytes")
  }

  var i = offset
  while i < data.len() {
    match data.byte_at(i) {
      null => fail .Protocol("cstr scan past end")
      0 => {
        let raw = data.slice(offset, i - offset)
        return Ok({value: raw.decode_lossy(), next: i + 1}) when lossy

        if let Ok(text) = raw.utf8() {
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

## Startup message. `settings` holds a name and a value in turn. A NUL would
## end a text early and turn the rest into further settings, so it is refused.
export pure startup_message(user: Str, database: Str, settings: List[Str] = []) -> Result[Bytes, PgError] {
  let texts = ["user", user, "database", database, @settings]
  for text in texts { fail .Protocol("NUL in a startup setting") when "\0" in text }

  let parts = collect {
    yield i32_bytes(196608)?
    for text in texts { yield @[text_bytes(text)?, zero_byte()?] }

    yield zero_byte()?
  }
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

## CancelRequest for a server process. It has no message kind.
export pure cancel_message(pid: Int, key: Int) -> Result[Bytes, PgError] {
  bytes.concat([i32_bytes(16)?, i32_bytes(CANCEL_CODE)?, i32_signed_bytes(pid)?, i32_signed_bytes(key)?])
}

## Process id and key from BackendKeyData. The key has four bytes in protocol 3.0.
export pure parse_backend_key_data(body: Bytes) -> Result[KeyData, PgError] {
  fail .Protocol("invalid BackendKeyData length") when body.len() != 8
  let pid = be32_signed_at(body, 0)?
  let key = be32_signed_at(body, 4)?
  Ok({pid: pid, key: key})
}

## Fields of an ErrorResponse. A failed startup, or a database without an
## encoding, may send text that is not UTF-8. Such bytes become U+FFFD, so
## that the SQLSTATE is not lost. `severity` is the untranslated word.
export pure parse_error_response(body: Bytes) -> Result[PgError, PgError] {
  var severity = ""
  var plain = null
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

    let parsed = cstr_with(body, offset + 1, true)?
    match field {
      86 => plain = parsed.value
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
      severity: plain ?? severity,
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
    fail .Auth("server requested cleartext password, which this client never sends")
  }

  if code == 5 {
    fail .Auth("server requested MD5 password, which this client never sends")
  }

  if code == 10 {
    fail .Auth("server requested a SASL login outside the startup")
  }

  if code == 11 {
    fail .Auth("server continued a SASL login that is not under way")
  }

  if code == 12 {
    fail .Auth("server ended a SASL login that is not under way")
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
  return Ok(b"") when want == 0

  let first = conn.sock.recv(want) ?? { return Err(PgError.Io(f"recv failed: {.message}")) }
  return Ok(first) when first.len() == want

  var got = first.len()
  fail .Io(f"connection closed while reading {want} bytes") when got == 0

  let chunks: List[Bytes] = collect {
    yield first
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

## Read one message. `head` holds the bytes of its header that were read before.
export proc read_message(conn: PgConn, head = b"") -> Result[WireMessage, PgError] {
  let header = if head.is_empty() {
    recv_exact(conn, 5)?
  } else {
    bytes.concat([head, recv_exact(conn, 5 - head.len())?])
  }
  let length = be32_signed_at(header, 1)?
  fail .Protocol(f"message length {length} is below minimum 4") when length < 4

  if length - 4 > MAX_BODY {
    fail .Protocol(f"message length {length} exceeds 16 MiB guard")
  }

  let body = recv_exact(conn, length - 4)?
  Ok(WireMessage(kind: utf8_of(header[..1])?, body:))
}

## Messages of one successful request, without notices, settings and
## ReadyForQuery, and the connection with its new transaction status.
export type Exchange = {conn: PgConn, messages: List[WireMessage]}

type Reply = {conn: PgConn, messages: List[WireMessage], failure: PgError?}

## Send one request and read through its ReadyForQuery. Every request goes
## through here. `frames` ends in Sync when `extended`, otherwise it is one
## Query. A reply that counts more than `max_reply` bytes is read to its end,
## dropped and refused. The server still runs all of the request.
##
## With `cancel_after`, a request that has not ended after that time is
## canceled once over a second connection. Its reply is still read to the
## end, so it is `Server` with code 57014, or the result if that came first, or
## `Protocol` if the reply passed `max_reply` before the cancel took effect.
## The server has the signal before this returns, so it cannot stop the next
## request. If the cancel itself fails, the connection is closed.
##
## After an error the connection is either in step with the server or
## closed. It is closed after `Io`, `Closed`, `Auth` and a `Server` error of
## severity FATAL or PANIC. Any later use of a closed one fails, also
## through an older `PgConn` record.
export proc exchange(
  conn: PgConn,
  frames: List[Bytes],
  extended: Bool,
  max_reply = MAX_REPLY,
  cancel_after: Duration? = null,
) -> Result[Exchange, PgError] {
  fail .Protocol(f"max_reply must be between 1 and {MAX_REPLY}") when max_reply < 1 or max_reply > MAX_REPLY
  fail .Closed("connection is closed") when conn.closed

  let reply = converse(conn, bytes.concat(frames), extended, max_reply, cancel_after) ?? { |lost|
    let _ = conn.sock.close()
    if let PgError.Protocol {message} = lost { return Err(PgError.Closed(f"connection closed: {message}")) }

    return Err(lost)
  }
  if let error = reply.failure { return Err(error) }

  Ok(Exchange(reply.conn, reply.messages))
}

pure notice(body: Bytes) -> Result[Notice, PgError] {
  if let PgError.Server {severity, code, message, detail, hint, ..} = parse_error_response(body)? {
    return Ok(Notice(severity:, code:, message:, detail:, hint:))
  }

  Err(.Protocol("a notice without fields"))
}

pure notification(body: Bytes) -> Result[Notification, PgError] {
  let pid = be32_signed_at(body, 0)?
  let channel = cstr_at(body, 4)?
  let payload = cstr_at(body, channel.next)?
  Ok(Notification(pid:, channel: channel.value, payload: payload.value))
}

## The connection after a message that can come at any time: a notice, a notification
## or a changed setting. Null for any other message.
export pure heard(conn: PgConn, msg: WireMessage) -> Result[PgConn?, PgError] {
  match msg.kind {
    "S" => Ok(conn)
    "N" => {
      return Ok(conn) when conn.notices.len() >= MAX_NOTICES
      Ok({...conn, notices: conn.notices.push(notice(msg.body)?)})
    }
    "A" => {
      return Ok(conn) when conn.notifications.len() >= MAX_NOTICES
      Ok({...conn, notifications: conn.notifications.push(notification(msg.body)?)})
    }
    else => Ok(null)
  }
}

# An Err from here means that the place in the message stream is lost. An
# error that leaves it known is the `failure` of the reply.
proc converse(
  conn: PgConn,
  request: Bytes,
  extended: Bool,
  max_reply: Int,
  cancel_after: Duration?,
) -> Result[Reply, PgError] {
  var working: PgConn = {...conn, notices: [], notifications: []}
  var messages: List[WireMessage] = []
  var held = 0
  var failure: PgError? = null
  var refusing = false
  let begun = monotonic()?
  var limit = cancel_after
  send_all(working, request)
  loop {
    var head = b""
    if let most = limit {
      head = begins(conn, most, begun)?
      if head.is_empty() {
        cancel(cancel_key(conn))
        limit = null
      }
    }

    let msg = read_message(working, head:)?
    if refusing and msg.kind == "3" {
      refusing = false
      continue
    }

    if let next = heard(working, msg)? {
      working = next
      continue
    }

    match msg.kind {
      "R" => let _ = parse_authentication(msg.body)?
      "E" => {
        let error = parse_error_response(msg.body) ?? { |malformed| malformed }
        let fatal = if let PgError.Server {severity, ..} = error { severity in ["FATAL", "PANIC"] } else { false }
        return Err(error) when fatal

        failure = failure ?? error
      }
      "Z" => {
        working.transaction_status = status_char(msg.body)?
        return Ok(Reply(conn: working, messages:, failure:)) unless refusing
      }
      "G" => {
        failure = failure ?? PgError.Protocol("COPY is not supported")
        send_all(working, copy_refusal(extended)?)
        refusing = extended
      }
      "H" => failure = failure ?? PgError.Protocol("COPY is not supported")
      "1" | "2" | "3" | "C" | "D" | "I" | "T" | "c" | "d" | "n" | "s" | "t" => {
        held += msg.body.len() + MESSAGE_COST
        if held > max_reply {
          failure = failure ?? PgError.Protocol(f"reply exceeds the limit of {max_reply} bytes")
        }

        if failure == null { messages += [msg] } else { messages = [] }
      }
      else => fail .Protocol(f"unexpected message {msg.kind}")
    }
  }
}

# First bytes of the next message, or none if the time is over, also when
# data waits. Else a reply that keeps coming would never be canceled.
proc begins(conn: PgConn, most: Duration, begun: Int) -> Result[Bytes, PgError] {
  let passed = time.millis((monotonic()? - begun) / 1000000)
  return Ok(b"") when passed >= most

  match conn.sock.recv(5, timeout: most - passed) {
    Ok(data) => {
      fail .Io("connection closed while waiting for a message") when data.is_empty()
      Ok(data)
    }
    Err(.Timeout) => Ok(b"")
    Err(e) => Err(.Io(f"recv failed: {e.message}"))
  }
}

proc monotonic() -> Result[Int, PgError] {
  if let Ok(now) = time.monotonic() { return Ok(now) }
  fail .Io("no monotonic clock")
}

# A server that waits for COPY data ignores the Sync of the request. One
# that already failed answers it. So the number of ReadyForQuery replies is
# unknown, and the reply to a harmless Close marks the last of them.
pure copy_refusal(extended: Bool) -> Result[Bytes, PgError] {
  let stop = framed_message("f", b"COPY is not supported\0")?
  return Ok(stop) unless extended

  let sync = sync_message()?
  bytes.concat([stop, sync, close_message("P", "")?, sync])
}

## Open a connection with the client encoding UTF8. An error closes it.
## `password` is used only when the server asks for SCRAM-SHA-256. With `tls` nothing but
## the request for TLS goes out before the certificate is checked; `Tls` says why that
## failed.
export proc connect(
  host: Str,
  port: Int,
  user: Str,
  database: Str,
  password: Str? = null,
  tls: Tls? = null,
) -> Result[PgConn, PgError] {
  let connect_result = net.connect(host, port)
  let sock = connect_result ?? {
    return Err(PgError.Io(f"connect to {host}:{port} failed: {.message}"))
  }
  let conn = PgConn(
    sock:,
    host:,
    port:,
    user:,
    database:,
    transaction_status: Idle,
    backend_pid: 0,
    backend_key: 0,
    closed: false,
    tls:,
  )
  start(conn, password) ?? { |lost|
    let _ = sock.close()
    return Err(lost)
  }
}

# Asks for TLS and starts it. Exactly one byte is read before the handshake. More of them
# were sent without protection, so they reach the handshake and make it fail.
proc secure(sock: TcpConnection, tls: Tls) -> Result[Unit, PgError] {
  sock.send(bytes.concat([i32_bytes(8)?, i32_bytes(TLS_CODE)?]), timeout: TLS_TIMEOUT) ?? {
    return Err(PgError.Io(f"send failed: {.message}"))
  }
  let answer = sock.recv(1, timeout: TLS_TIMEOUT) ?? { return Err(PgError.Io(f"recv failed: {.message}")) }
  match answer {
    b"S" => {}
    b"N" => fail .Tls("the server does not offer TLS")
    b"" => fail .Io("connection closed while asking for TLS")
    else => fail .Tls("the server did not understand the request for TLS")
  }

  let done = if let roots = tls.ca_certificate {
    sock.tls_connect(tls.server_name, ca_certificate: roots, timeout: TLS_TIMEOUT)
  } else {
    sock.tls_connect(tls.server_name, timeout: TLS_TIMEOUT)
  }
  done ?? { return Err(PgError.Tls(f"TLS with {tls.server_name} failed: {.message}")) }
}

# Where a SCRAM login stands. `proof` is there once the client has answered the challenge,
# and `proved` is true once the server has shown that it knows the password too.
type Login = {nonce: Str, proof: scram.Proof?, proved: Bool}

proc begin_login(conn: PgConn, body: Bytes, password: Str?) -> Result[Login, PgError] {
  fail .Auth("the server asks for a password, and none was given") when password == null

  let offered = utf8_of(body[4..])?.split("\0")
  fail .Auth(f"the server offers no {MECHANISM} login") unless MECHANISM in offered
  let fresh = random.secure_bytes(18) ?? { return Err(PgError.Auth(f"no random bytes: {.message}")) }
  let login = Login(nonce: fresh.base64(), proof: null, proved: false)
  let first = bytes.from_text(scram.first_message(login.nonce))
  let parts = [text_bytes(MECHANISM)?, zero_byte()?, i32_bytes(first.len())?, first]
  send_all(conn, framed_message("p", bytes.concat(parts))?)
  login
}

proc start(opened: PgConn, password: Str?) -> Result[PgConn, PgError] {
  if let tls = opened.tls { secure(opened.sock, tls) }

  var conn = opened
  var login: Login? = null
  var admitted = false
  send_all(conn, startup_message(conn.user, conn.database, settings: ["client_encoding", "UTF8"])?)
  loop {
    let msg = read_message(conn)?
    match msg.kind {
      "R" => {
        let code = be32_signed_at(msg.body, 0)?
        fail .Auth(f"unexpected authentication request code {code} after the login") when admitted

        if let going = login {
          if code == 11 and going.proof == null {
            let proof = scram.prove(password ?? "", going.nonce, utf8_of(msg.body[4..])?) ?? {
              return Err(PgError.Auth(.message))
            }
            send_all(conn, framed_message("p", bytes.from_text(proof.message))?)
            login = Login(nonce: going.nonce, proof:, proved: false)
            continue
          }

          if let proof = going.proof {
            if code == 12 and ! going.proved {
              scram.check(utf8_of(msg.body[4..])?, proof) ?? { return Err(PgError.Auth(.message)) }
              login = Login(nonce: going.nonce, proof:, proved: true)
              continue
            }
          }

          fail .Auth("the server left the login before it proved that it knows the password") unless going.proved
        } else if code == 10 {
          login = begin_login(conn, msg.body, password)?
          continue
        }

        let _ = parse_authentication(msg.body)?
        admitted = true
      }
      "S" => let _ = parse_parameter_status(msg.body)?
      "K" => {
        let key = parse_backend_key_data(msg.body)?
        conn.backend_pid = key.pid
        conn.backend_key = key.key
      }
      "Z" => {
        fail .Auth("the server went on without a login") unless admitted

        conn.transaction_status = status_char(msg.body)?
        return Ok(conn)
      }
      "E" => return Err(parse_error_response(msg.body)?)
      "N" => {}
      else => fail .Protocol(f"unexpected message {msg.kind} during startup")
    }
  }
}

## Ordered statement results and the connection after ReadyForQuery.
export type BatchOutcome = {conn: PgConn, results: List[QueryResult]}

## Run one simple-query message. Empty input returns no results.
## A server error discards earlier results and drains through ReadyForQuery.
## So does a reply over `max_reply` bytes in all, at most MAX_REPLY. Rows
## without a description before or a CommandComplete after them are refused.
export proc query_all(
  conn: PgConn,
  sql: Str,
  max_reply = MAX_REPLY,
  cancel_after: Duration? = null,
) -> Result[BatchOutcome, PgError] {
  let done = exchange(conn, [query_message(sql)?], false, max_reply:, cancel_after:)?
  # True between RowDescription and CommandComplete.
  var described = false
  # True after the end of a statement, or of an empty input.
  var ended = false
  var columns: List[Column] = []
  var rows: List[Row] = []
  var results: List[QueryResult] = []
  for msg in done.messages {
    match msg.kind {
      "T" => {
        fail .Protocol("missing CommandComplete") when described
        columns = parse_row_description(msg.body)?
        described = true
      }
      "D" => {
        fail .Protocol("DataRow without RowDescription") unless described
        let row = parse_data_row(msg.body, columns.len())?
        rows += [row]
      }
      "C" => {
        let tag_parsed = cstr_at(msg.body, 0)?
        results += [{command_tag: tag_parsed.value, columns: columns, rows: rows}]
        columns = []
        rows = []
        described = false
        ended = true
      }
      "I" => ended = true
      else => fail .Protocol(f"unexpected message {msg.kind} during query")
    }
  }

  fail .Protocol("missing CommandComplete") when described or ! ended

  Ok({conn: done.conn, results: results})
}

## Return one result or an empty result for empty input. Multiple completed
## statements fail after execution. Use query_all to retain their results.
export proc query(
  conn: PgConn,
  sql: Str,
  max_reply = MAX_REPLY,
  cancel_after: Duration? = null,
) -> Result[QueryOutcome, PgError] {
  let batch = query_all(conn, sql, max_reply:, cancel_after:)?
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
  if max_rows < 1 or max_rows > MAX_EXTENDED_ROWS {
    fail .Protocol(f"max_rows must be between 1 and {MAX_EXTENDED_ROWS}")
  }

  let messages = [
    parse_message(sql)?,
    bind_message(params)?,
    describe_portal_message()?,
    execute_message(max_rows)?,
    sync_message()?,
  ]
  let done = exchange(conn, messages, true)?
  var columns: List[Column] = []
  var rows: List[Row] = []
  var command_tag = ""
  var suspended = false
  var complete = false
  for msg in done.messages {
    fail .Protocol("unexpected response after Execute completion") when complete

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
      else => fail .Protocol(f"unexpected message {msg.kind} during extended query")
    }
  }

  fail .Protocol("missing Execute completion") unless complete
  Ok(ExtendedOutcome(conn: done.conn, result: QueryResult(command_tag:, columns:, rows:), suspended:))
}

## The isolation levels of a transaction.
export enum Isolation { ReadCommitted, RepeatableRead, Serializable }

## Begin a transaction. A connection that is already in one is refused, because the
## server would only warn and go on in the open one.
export proc begin(conn: PgConn, isolation: Isolation = .ReadCommitted, read_only = false) -> Result[PgConn, PgError] {
  fail .Protocol("a transaction is already open") unless conn.transaction_status == .Idle

  let level = match isolation {
    ReadCommitted => "READ COMMITTED"
    RepeatableRead => "REPEATABLE READ"
    Serializable => "SERIALIZABLE"
  }
  let access = if read_only { "READ ONLY" } else { "READ WRITE" }
  Ok(query(conn, f"BEGIN ISOLATION LEVEL {level} {access}")?.conn)
}

## Commit. The server answers the COMMIT of a failed transaction with a rollback and no
## error. That is `Server` with code 25P02 here, so that lost work is not taken for saved.
export proc commit(conn: PgConn) -> Result[PgConn, PgError] {
  let done = query(conn, "COMMIT")?
  if done.result.command_tag == "ROLLBACK" {
    fail .Server(
      severity: "ERROR",
      code: "25P02",
      message: "the transaction had failed and was rolled back",
      detail: null,
      hint: null,
      position: null,
      schema: null,
      table: null,
      column: null,
      data_type: null,
      constraint: null,
    )
  }

  Ok(done.conn)
}

## Roll back, also after an error. Without an open transaction the server only warns.
export proc rollback(conn: PgConn) -> Result[PgConn, PgError] {
  Ok(query(conn, "ROLLBACK")?.conn)
}

## What `cancel` needs to know. The key is a secret: whoever has it can stop
## the requests of its connection.
## With `tls` it goes out over TLS, like the connection it belongs to.
export type CancelKey = {host: Str, port: Int, pid: Int, key: Int, tls: Tls? = null}

## The key for `cancel`. It holds no socket, so another worker or process can use it.
export pure cancel_key(conn: PgConn) -> CancelKey {
  CancelKey(host: conn.host, port: conn.port, pid: conn.backend_pid, key: conn.backend_key, tls: conn.tls)
}

## Ask the server, over a second connection, to stop the request that runs on
## the connection of `target`. Ok means that the server took the request, also
## if the key is wrong or nothing runs. A stopped request returns `Server`
## with code 57014, and its connection stays in step. A cancel that comes
## after the request ended can stop the next one.
export proc cancel(target: CancelKey, timeout = 10s) -> Result[Unit, PgError] {
  fail .Protocol("the server gave no cancellation key") when target.pid == 0

  let sock = net.connect(target.host, target.port, timeout:) ?? {
    return Err(PgError.Io(f"connect to {target.host}:{target.port} failed: {.message}"))
  }
  let answer = deliver_cancel(sock, target, timeout)
  let _ = sock.close()
  answer
}

# The server closes the connection, without a reply, after it has acted.
proc deliver_cancel(sock: TcpConnection, target: CancelKey, timeout: Duration) -> Result[Unit, PgError] {
  if let tls = target.tls { secure(sock, tls) }

  let message = cancel_message(target.pid, target.key)?
  let _ = sock.send(message, timeout:) ?? { return Err(PgError.Io(f"send failed: {.message}")) }
  let reply = sock.recv(1, timeout:) ?? { return Err(PgError.Io(f"recv failed: {.message}")) }
  fail .Protocol("unexpected reply to a cancel request") unless reply.is_empty()
}

## Send Terminate and close the socket. A connection that is already closed,
## by this call or by an error, reports `Closed`.
export proc close(conn: PgConn) -> Result[PgConn, PgError] {
  fail .Closed("connection already closed") when conn.closed

  let _ = conn.sock.send(terminate_message()?)
  fail .Closed("connection already closed") when conn.sock.close() is Err(_)

  var working = conn
  working.closed = true
  working
}
