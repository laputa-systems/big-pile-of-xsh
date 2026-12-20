##! Mock PostgreSQL backend for the xpg L1/L2 slice.
##
## Speaks just enough of the PostgreSQL frontend/backend protocol
## (version 3.0) to exercise `pg.xsh` end to end on loopback:
## startup handshake (no password), simple Query, bounded unnamed
## extended Query (Parse, Bind, Describe portal, Execute, Sync),
## RowDescription / DataRow / CommandComplete / ReadyForQuery,
## ErrorResponse, and Terminate.
##
## Usage: `xsh mock_server.xsh PORT_FILE`
## Binds 127.0.0.1 on port 0, writes the chosen port (decimal,
## no newline) to PORT_FILE, then serves until the process is
## signalled or the client disconnects and a new accept times out.
## The server is intentionally single-connection: it accepts one
## connection, serves it, and exits on Terminate or EOF. This
## matches the L1 test harness, which starts a fresh server per
## test case.
##
## Deterministic canned data (synthetic only):
## - `SELECT 1` -> one row, one column `?column?` (int4, text "1")
## - `SELECT 1, 2, 'three'` -> one row, three int4/text columns
## - `SELECT * FROM items` -> two rows with id/name columns
## - `SELECT NULL` -> one row, one column, NULL value
## - `SELECT 1.5, true, 'hello'` -> typed float8/bool/text row
## - `SELECT pg_backend_pid()` -> the mock's fixed pid 424242
## - `SELECT bad syntax` / `SYNTAX ERROR` -> ErrorResponse 42601
## - `SELECT auth_md5` -> AuthenticationMD5 request (client must fail)
## - extended `SELECT $1::text AS value` -> echoes bound text or NULL
## - extended `SELECT $1::text AS first, $2::text AS second` -> two bound cells
## - extended `SELECT $1::int AS value` -> int4 row or ErrorResponse 22P02
## - extended `SELECT n FROM generate_series(1, 5) AS n` -> five rows;
##   Execute max_rows may end in PortalSuspended
## - any other query -> EmptyQueryResponse, or a syntax error for
##   statements starting with `BAD` or unknown extended SQL
##
## The server never reads passwords and never writes to disk
## except the port file given on the command line.
##
## Frame construction reuses the same big-endian helpers as the
## client (pack_be / unpack_be / bytes.concat). A second
## implementation of the framing in the mock is deliberate: the
## client and server agree only on the wire format, not on code.

error MockError = Io | Protocol

type ColumnDef = {name: Str, type_oid: Int, type_size: Int}

type ScriptRow = List[Str?]

type WireMessage = {kind: Str, body: Bytes}

type ReplyPlan = {
  columns: List[ColumnDef],
  rows: List[ScriptRow],
  tag: Str,
  is_error: Bool,
  error_code: Str,
  error_message: Str,
}

type CstrResult = {value: Str, next: Int}

type ParsedParse = {name: Str, sql: Str}

type ParsedBind = {
  portal: Str,
  statement: Str,
  params: List[Str?],
  binary_param: Bool,
  binary_result: Bool,
}

type ParsedDescribe = {is_portal: Bool, name: Str}

type ParsedExecute = {portal: Str, max_rows: Int}

pure i32_bytes(value: Int) -> Result[Bytes, MockError] {
  if let Ok(v) = bytes.pack_be(value, 4) {
    return Ok(v)
  } else {
    fail .Protocol(f"could not pack i32 {value}")
  }
}

pure i16_bytes(value: Int) -> Result[Bytes, MockError] {
  if let Ok(v) = bytes.pack_be(value, 2) {
    return Ok(v)
  } else {
    fail .Protocol(f"could not pack i16 {value}")
  }
}

pure signed32(value: Int) -> Int {
  guard value >= 0 else {
    return 4294967296 + value
  }

  value
}

pure signed16(value: Int) -> Int {
  guard value >= 0 else {
    return 65536 + value
  }

  value
}

pure i16_signed(value: Int) -> Result[Bytes, MockError] {
  i16_bytes(signed16(value))
}

pure zero_byte() -> Result[Bytes, MockError] {
  if let Ok(v) = bytes.from_ints([0]) {
    return Ok(v)
  } else {
    fail .Protocol("could not build zero byte")
  }
}

pure one_byte(value: Int) -> Result[Bytes, MockError] {
  if let Ok(v) = bytes.from_ints([value]) {
    return Ok(v)
  } else {
    fail .Protocol(f"byte value out of range: {value}")
  }
}

pure text_bytes(text: Str) -> Result[Bytes, MockError] {
  bytes.from_text(text)
}

pure frame(kind: Str, payload: Bytes) -> Result[Bytes, MockError] {
  let len = payload.len() + 4
  let first = kind.byte_at(0) ?? -1
  fail .Protocol("message kind is empty") when first < 0

  bytes.concat([one_byte(first)?, i32_bytes(len)?, payload])
}

pure cstr(text: Str) -> Result[Bytes, MockError] {
  bytes.concat([text_bytes(text)?, zero_byte()?])
}

pure unpack_u16_at(data: Bytes, offset: Int) -> Result[Int, MockError] {
  if offset < 0 or offset + 2 > data.len() {
    fail .Protocol(f"i16 read past end of {data.len()} bytes at offset {offset}")
  }

  let result = bytes.unpack_be(data, 2, offset:)
  if let Ok(v) = result {
    return Ok(v)
  }

  fail .Protocol(f"could not unpack i16 at offset {offset}")
}

pure unpack_u32_at(data: Bytes, offset: Int) -> Result[Int, MockError] {
  if offset < 0 or offset + 4 > data.len() {
    fail .Protocol(f"i32 read past end of {data.len()} bytes at offset {offset}")
  }

  let result = bytes.unpack_be(data, 4, offset:)
  if let Ok(v) = result {
    return Ok(v)
  }

  fail .Protocol(f"could not unpack i32 at offset {offset}")
}

pure unpack_signed32_at(data: Bytes, offset: Int) -> Result[Int, MockError] {
  let v = unpack_u32_at(data, offset)?
  return Ok(v - 4294967296) when v >= 2147483648
  Ok(v)
}

pure cstr_at(data: Bytes, offset: Int) -> Result[CstrResult, MockError] {
  if offset < 0 or offset > data.len() {
    fail .Protocol(f"cstr offset {offset} out of range for {data.len()} bytes")
  }

  var i = offset
  while i < data.len() {
    match data.byte_at(i) {
      null => fail .Protocol("cstr scan past end")
      0 => {
        let text_result = data.slice(offset, i - offset).utf8()
        if let Ok(text) = text_result {
          return Ok({value: text, next: i + 1})
        }

        fail .Protocol("cstr is not valid UTF-8")
      }
      else => i += 1
    }
  }

  Err(.Protocol("unterminated cstr"))
}

pure parse_parse_message(body: Bytes) -> Result[ParsedParse, MockError] {
  let name = cstr_at(body, 0)?
  let sql = cstr_at(body, name.next)?
  let type_count = unpack_u16_at(body, sql.next)?
  fail .Protocol("Parse message has trailing bytes") when sql.next + 2 + type_count * 4 != body.len()
  Ok({name: name.value, sql: sql.value})
}

pure parse_bind_message(body: Bytes) -> Result[ParsedBind, MockError] {
  let portal = cstr_at(body, 0)?
  let statement = cstr_at(body, portal.next)?
  var offset = statement.next
  let format_count = unpack_u16_at(body, offset)?
  offset += 2
  var binary_param = false
  var i = 0
  while i < format_count {
    let code = unpack_u16_at(body, offset)?
    binary_param = binary_param or code != 0
    offset += 2
    i += 1
  }

  let param_count = unpack_u16_at(body, offset)?
  offset += 2
  i = 0
  let params: List[Str?] = collect {
    while i < param_count {
      let length = unpack_signed32_at(body, offset)?
      offset += 4
      if length == -1 {
        yield null
      } else if length < -1 {
        fail .Protocol(f"invalid Bind parameter length {length}")
      } else {
        if offset + length > body.len() {
          fail .Protocol("Bind parameter overruns message body")
        }

        let text_result = body.slice(offset, length).utf8()
        if let Ok(text) = text_result {
          yield text
        } else {
          fail .Protocol("Bind parameter is not valid UTF-8")
        }

        offset += length
      }

      i += 1
    }
  }

  let result_format_count = unpack_u16_at(body, offset)?
  offset += 2
  var binary_result = false
  i = 0
  while i < result_format_count {
    let code = unpack_u16_at(body, offset)?
    binary_result = binary_result or code != 0
    offset += 2
    i += 1
  }

  fail .Protocol("trailing Bind bytes") when offset != body.len()
  Ok({
    portal: portal.value,
    statement: statement.value,
    params: params,
    binary_param: binary_param,
    binary_result: binary_result,
  })
}

pure parse_describe_message(body: Bytes) -> Result[ParsedDescribe, MockError] {
  let target = body.byte_at(0) ?? -1
  fail .Protocol("Describe target is missing") when target != 80 and target != 83
  let name = cstr_at(body, 1)?
  fail .Protocol("trailing Describe bytes") when name.next != body.len()
  Ok({is_portal: target == 80, name: name.value})
}

pure parse_execute_message(body: Bytes) -> Result[ParsedExecute, MockError] {
  let portal = cstr_at(body, 0)?
  fail .Protocol("Execute body truncated") when portal.next + 4 > body.len()
  let max_rows = unpack_signed32_at(body, portal.next)?
  fail .Protocol("Execute max_rows is negative") when max_rows < 0
  fail .Protocol("trailing Execute bytes") when portal.next + 4 != body.len()
  Ok({portal: portal.value, max_rows: max_rows})
}

pure auth_ok_frame() -> Result[Bytes, MockError] {
  frame("R", i32_bytes(0)?)
}

pure auth_md5_frame(salt: Bytes) -> Result[Bytes, MockError] {
  frame("R", bytes.concat([i32_bytes(5)?, salt]))
}

pure parameter_status_frame(name: Str, value: Str) -> Result[Bytes, MockError] {
  frame("S", bytes.concat([cstr(name)?, cstr(value)?]))
}

pure backend_key_data_frame(pid: Int, key: Int) -> Result[Bytes, MockError] {
  frame("K", bytes.concat([i32_bytes(signed32(pid))?, i32_bytes(signed32(key))?]))
}

pure ready_frame(status: Str) -> Result[Bytes, MockError] {
  let first = status.byte_at(0) ?? -1
  fail .Protocol("ready status is empty") when first < 0

  frame("Z", one_byte(first)?)
}

pure error_response_frame(severity: Str, code: Str, message: Str) -> Result[Bytes, MockError] {
  var parts = []
  parts += [one_byte(83)?, cstr(severity)?]
  parts += [one_byte(67)?, cstr(code)?]
  parts += [one_byte(77)?, cstr(message)?]
  parts += [zero_byte()?]
  frame("E", bytes.concat(parts))
}

pure row_description_frame(columns: List[ColumnDef]) -> Result[Bytes, MockError] {
  let parts: List[Bytes] = collect {
    yield i16_bytes(columns.len())?
    for col in columns {
      yield cstr(col.name)?
      yield i32_bytes(0)?
      yield i16_bytes(0)?
      yield i32_bytes(col.type_oid)?
      yield i16_signed(col.type_size)?
      yield i32_bytes(signed32(-1))?
      yield i16_bytes(0)?
    }
  }

  frame("T", bytes.concat(parts))
}

pure data_row_frame(row: ScriptRow) -> Result[Bytes, MockError] {
  let parts: List[Bytes] = collect {
    yield i16_bytes(row.len())?
    for field in row {
      match field {
        null => yield i32_bytes(signed32(-1))?
        value => {
          let text = value ?? ""
          let field_bytes = bytes.from_text(text)
          yield @[i32_bytes(field_bytes.len())?, field_bytes]
        }
      }
    }
  }

  frame("D", bytes.concat(parts))
}

pure command_complete_frame(tag: Str) -> Result[Bytes, MockError] {
  frame("C", cstr(tag)?)
}

pure empty_query_frame() -> Result[Bytes, MockError] {
  frame("I", b"")
}

pure parse_complete_frame() -> Result[Bytes, MockError] {
  frame("1", b"")
}

pure bind_complete_frame() -> Result[Bytes, MockError] {
  frame("2", b"")
}

pure no_data_frame() -> Result[Bytes, MockError] {
  frame("n", b"")
}

pure portal_suspended_frame() -> Result[Bytes, MockError] {
  frame("s", b"")
}

proc recv_exact(conn: TcpConnection, want: Int) -> Result[Bytes, MockError] {
  var buffer = b""
  while buffer.len() < want {
    let recv_result = conn.recv(want - buffer.len())
    let chunk = recv_result ?? {
      return Err(MockError.Io(f"recv failed: {.message}"))
    }
    if chunk.is_empty() {
      fail .Protocol(f"connection closed while reading {want} bytes (got {buffer.len()})")
    }

    buffer = bytes.concat([buffer, chunk])
  }

  buffer
}

proc read_startup_message(conn: TcpConnection) -> Result[Bytes, MockError] {
  let length_bytes = recv_exact(conn, 4)?
  let length_result = bytes.unpack_be(length_bytes, 4)
  let length = if let Ok(v) = length_result {
    v
  } else {
    fail .Protocol("could not unpack startup length")
  }
  fail .Protocol(f"startup length {length} is too small") when length < 8

  recv_exact(conn, length - 4)
}

proc read_message(conn: TcpConnection) -> Result[WireMessage, MockError] {
  let head = recv_exact(conn, 5)?
  let kind_byte = head.byte_at(0) ?? -1
  fail .Protocol("message header is empty") when kind_byte < 0

  let length_result = bytes.unpack_be(head.slice(1, 4), 4)
  let length = if let Ok(v) = length_result {
    v
  } else {
    fail .Protocol("could not unpack message length")
  }
  fail .Protocol(f"message length {length} is below minimum 4") when length < 4

  if length - 4 > 16777216 {
    fail .Protocol(f"message length {length} exceeds 16 MiB guard")
  }

  let body = recv_exact(conn, length - 4)?
  let kind_result = one_byte(kind_byte)
  let kind = match kind_result {
    Ok(v) => {
      if let Ok(text) = v.utf8() {
        text
      } else {
        fail .Protocol("message kind is not valid UTF-8")
      }
    },
    Err(e) => {
      return Err(e)
    },
  }
  Ok({kind: kind, body: body})
}

pure plan_for(sql: Str) -> ReplyPlan {
  if sql == "SELECT 1" {
    return {
      columns: [{name: "?column?", type_oid: 23, type_size: 4}],
      rows: [["1"]],
      tag: "SELECT 1",
      is_error: false,
      error_code: "",
      error_message: "",
    }
  }

  if sql == "SELECT 1, 2, 'three'" {
    return {
      columns: [
        {
          name: "?column?",
          type_oid: 23,
          type_size: 4,
        },
        {
          name: "?column?",
          type_oid: 23,
          type_size: 4,
        },
        {
          name: "?column?",
          type_oid: 25,
          type_size: -1,
        },
      ],
      rows: [
        [
          "1",
          "2",
          "three",
        ],
      ],
      tag: "SELECT 1",
      is_error: false,
      error_code: "",
      error_message: "",
    }
  }

  if sql == "SELECT * FROM items" {
    return {
      columns: [{name: "id", type_oid: 23, type_size: 4}, {name: "name", type_oid: 25, type_size: -1}],
      rows: [["1", "alpha"], ["2", "beta"]],
      tag: "SELECT 2",
      is_error: false,
      error_code: "",
      error_message: "",
    }
  }

  if sql == "SELECT NULL" {
    return {
      columns: [{name: "?column?", type_oid: 25, type_size: -1}],
      rows: [[null]],
      tag: "SELECT 1",
      is_error: false,
      error_code: "",
      error_message: "",
    }
  }

  if sql == "SELECT 1.5, true, 'hello'" {
    return {
      columns: [
        {
          name: "?column?",
          type_oid: 701,
          type_size: 8,
        },
        {
          name: "?column?",
          type_oid: 16,
          type_size: 1,
        },
        {
          name: "?column?",
          type_oid: 25,
          type_size: -1,
        },
      ],
      rows: [
        [
          "1.5",
          "t",
          "hello",
        ],
      ],
      tag: "SELECT 1",
      is_error: false,
      error_code: "",
      error_message: "",
    }
  }

  if sql == "SELECT pg_backend_pid()" {
    return {
      columns: [{name: "pg_backend_pid", type_oid: 23, type_size: 4}],
      rows: [["424242"]],
      tag: "SELECT 1",
      is_error: false,
      error_code: "",
      error_message: "",
    }
  }

  if sql.starts_with("BAD") {
    return {
      columns: [],
      rows: [],
      tag: "",
      is_error: true,
      error_code: "42601",
      error_message: "syntax error at or near \"BAD\"",
    }
  }

  if sql == "SELECT bad syntax" {
    return {
      columns: [],
      rows: [],
      tag: "",
      is_error: true,
      error_code: "42601",
      error_message: "syntax error at or near \"bad\"",
    }
  }

  if sql == "SELECT auth_md5" {
    return {
      columns: [],
      rows: [],
      tag: "",
      is_error: true,
      error_code: "28000",
      error_message: "mock: auth_md5 sentinel",
    }
  }

  {columns: [], rows: [], tag: "", is_error: false, error_code: "", error_message: ""}
}

pure extended_param_count(sql: Str) -> Int {
  return 1 when sql == "SELECT $1::text AS value"
  return 2 when sql == "SELECT $1::text AS first, $2::text AS second"
  return 1 when sql == "SELECT $1::int AS value"
  return 0 when sql == "SELECT n FROM generate_series(1, 5) AS n"
  -1
}

pure extended_columns(sql: Str) -> List[ColumnDef] {
  if sql == "SELECT $1::text AS value" {
    return [{name: "value", type_oid: 25, type_size: -1}]
  }

  if sql == "SELECT $1::text AS first, $2::text AS second" {
    return [
      {
        name: "first",
        type_oid: 25,
        type_size: -1,
      },
      {
        name: "second",
        type_oid: 25,
        type_size: -1,
      },
    ]
  }

  if sql == "SELECT $1::int AS value" {
    return [{name: "value", type_oid: 23, type_size: 4}]
  }

  if sql == "SELECT n FROM generate_series(1, 5) AS n" {
    return [{name: "n", type_oid: 23, type_size: 4}]
  }

  []
}

pure extended_plan(sql: Str, params: List[Str?]) -> ReplyPlan {
  if sql == "SELECT $1::text AS value" {
    let row: ScriptRow = [params[0]]
    return {
      columns: extended_columns(sql),
      rows: [row],
      tag: "SELECT 1",
      is_error: false,
      error_code: "",
      error_message: "",
    }
  }

  if sql == "SELECT $1::text AS first, $2::text AS second" {
    let row: ScriptRow = [params[0], params[1]]
    return {
      columns: extended_columns(sql),
      rows: [row],
      tag: "SELECT 1",
      is_error: false,
      error_code: "",
      error_message: "",
    }
  }

  if sql == "SELECT $1::int AS value" {
    match params[0] {
      null => {
        let null_row: ScriptRow = [null]
        return {
          columns: extended_columns(sql),
          rows: [null_row],
          tag: "SELECT 1",
          is_error: false,
          error_code: "",
          error_message: "",
        }
      }
      value => {
        let text = value ?? ""
        let parsed = text.parse_int()
        if let Ok(number) = parsed {
          let canonical = f"{number}"
          let int_row: ScriptRow = [canonical]
          return {
            columns: extended_columns(sql),
            rows: [int_row],
            tag: "SELECT 1",
            is_error: false,
            error_code: "",
            error_message: "",
          }
        } else {
          return {
            columns: [],
            rows: [],
            tag: "",
            is_error: true,
            error_code: "22P02",
            error_message: f"invalid input syntax for type integer: {text}",
          }
        }
      }
    }
  }

  if sql == "SELECT n FROM generate_series(1, 5) AS n" {
    return {
      columns: extended_columns(sql),
      rows: [["1"], ["2"], ["3"], ["4"], ["5"]],
      tag: "SELECT 5",
      is_error: false,
      error_code: "",
      error_message: "",
    }
  }

  {
    columns: [],
    rows: [],
    tag: "",
    is_error: true,
    error_code: "42601",
    error_message: "mock: unsupported extended query",
  }
}

proc send_all(conn: TcpConnection, data: Bytes) -> Result[Unit, MockError] {
  match conn.send(data) {
    Ok(_) => return Ok(())
    Err(e) => fail .Io(f"send failed: {e.message}")
  }
}

proc serve_connection(conn: TcpConnection) -> Result[Unit, MockError] {
  let _ = read_startup_message(conn)?
  send_all(conn, auth_ok_frame()?)
  send_all(conn, parameter_status_frame("server_version", "17.0 (mock)")?)
  send_all(conn, parameter_status_frame("client_encoding", "UTF8")?)
  send_all(conn, parameter_status_frame("standard_conforming_strings", "on")?)
  send_all(conn, backend_key_data_frame(424242, 987654321)?)
  send_all(conn, ready_frame("I")?)
  var statement_sql = ""
  var portal_sql = ""
  var portal_params = []
  var portal_bound = false
  var extended_failed = false
  loop {
    let msg = read_message(conn)?
    match msg.kind {
      "Q" => {
        let sql_result = msg.body.slice(0, msg.body.len() - 1).utf8()
        let sql = if let Ok(v) = sql_result {
          v
        } else {
          fail .Protocol("query body is not valid UTF-8")
        }
        if sql == "SELECT auth_md5" {
          let salt_result = bytes.from_ints([1, 2, 3, 4])
          let salt = if let Ok(v) = salt_result {
            v
          } else {
            fail .Protocol("could not build auth salt")
          }
          send_all(conn, auth_md5_frame(salt)?)
          return Ok(())
        }

        let multi = sql == "SELECT 1; SELECT NULL"
        if multi {
          let first = plan_for("SELECT 1")
          send_all(conn, row_description_frame(first.columns)?)
          send_all(conn, data_row_frame(first.rows[0])?)
          send_all(conn, command_complete_frame(first.tag)?)
        }

        let plan = plan_for(if multi { "SELECT NULL" } else { sql })
        if plan.is_error {
          send_all(conn, error_response_frame("ERROR", plan.error_code, plan.error_message)?)
          send_all(conn, parameter_status_frame("client_encoding", "UTF8")?)
          send_all(conn, ready_frame("I")?)
        } else if plan.columns.is_empty() {
          send_all(conn, empty_query_frame()?)
          send_all(conn, ready_frame("I")?)
        } else {
          send_all(conn, row_description_frame(plan.columns)?)
          for row in plan.rows {
            send_all(conn, data_row_frame(row)?)
          }

          send_all(conn, command_complete_frame(plan.tag)?)
          send_all(conn, ready_frame("I")?)
        }
      }
      "P" => {
        if ! extended_failed {
          let parsed = parse_parse_message(msg.body)?
          let expected_params = extended_param_count(parsed.sql)
          if parsed.name != "" {
            send_all(conn, error_response_frame("ERROR", "08P01", "mock supports unnamed statements only")?)
            extended_failed = true
          } else if parsed.sql.starts_with("BAD") {
            send_all(conn, error_response_frame("ERROR", "42601", "syntax error at or near \"BAD\"")?)
            extended_failed = true
          } else if expected_params < 0 {
            send_all(conn, error_response_frame("ERROR", "42601", "mock: unsupported extended query")?)
            extended_failed = true
          } else {
            statement_sql = parsed.sql
            send_all(conn, parse_complete_frame()?)
          }
        }
      }
      "B" => {
        if ! extended_failed {
          let bound = parse_bind_message(msg.body)?
          let expected_params = extended_param_count(statement_sql)
          if bound.portal != "" or bound.statement != "" {
            send_all(conn, error_response_frame("ERROR", "08P01", "mock supports unnamed portal and statement only")?)
            extended_failed = true
          } else if statement_sql == "" or expected_params < 0 {
            send_all(conn, error_response_frame("ERROR", "26000", "prepared statement does not exist")?)
            extended_failed = true
          } else if bound.binary_param or bound.binary_result {
            send_all(conn, error_response_frame("ERROR", "08P01", "mock supports text format only")?)
            extended_failed = true
          } else if bound.params.len() != expected_params {
            send_all(conn, error_response_frame("ERROR", "08P01", "bind parameter count does not match")?)
            extended_failed = true
          } else {
            portal_sql = statement_sql
            portal_params = bound.params
            portal_bound = true
            send_all(conn, bind_complete_frame()?)
          }
        }
      }
      "D" => {
        if ! extended_failed {
          let described = parse_describe_message(msg.body)?
          if ! described.is_portal or described.name != "" or ! portal_bound {
            send_all(conn, error_response_frame("ERROR", "26000", "mock supports unnamed portal only")?)
            extended_failed = true
          } else {
            let columns = extended_columns(portal_sql)
            if columns.is_empty() {
              send_all(conn, no_data_frame()?)
            } else {
              send_all(conn, row_description_frame(columns)?)
            }
          }
        }
      }
      "E" => {
        if ! extended_failed {
          let executed = parse_execute_message(msg.body)?
          if executed.portal != "" or ! portal_bound {
            send_all(conn, error_response_frame("ERROR", "26000", "mock portal does not exist")?)
            extended_failed = true
          } else {
            let plan = extended_plan(portal_sql, portal_params)
            if plan.is_error {
              send_all(conn, error_response_frame("ERROR", plan.error_code, plan.error_message)?)
              extended_failed = true
            } else {
              var sent = 0
              var hit_limit = false
              for row in plan.rows {
                if executed.max_rows > 0 and sent >= executed.max_rows {
                  hit_limit = true
                  break
                }

                send_all(conn, data_row_frame(row)?)
                sent += 1
              }

              if hit_limit {
                send_all(conn, portal_suspended_frame()?)
              } else {
                send_all(conn, command_complete_frame(plan.tag)?)
              }
            }
          }
        }
      }
      "S" => {
        send_all(conn, ready_frame("I")?)
        extended_failed = false
        portal_sql = ""
        portal_params = []
        portal_bound = false
        statement_sql = ""
      }
      "X" => return Ok(())
      else => fail .Protocol(f"mock does not handle message kind {msg.kind}")
    }
  }
}

proc main(...argv: List[Str]) {
  let port_file_arg = argv.get(0)
  if let Ok(path_text) = port_file_arg {
    let listener = net.listen("127.0.0.1", 0)?
    let port_text = f"{listener.port}"
    fp"{path_text}".write(port_text)
    let conn = listener.accept()?
    let served = serve_connection(conn)
    let closed = conn.close()
    listener.close()
    fail "mock connection failed" when served is Err(_)
    fail "mock connection close failed" when closed is Err(_)
  } else {
    print "usage: mock_server.xsh PORT_FILE"
    exit 2
  }
}
