##! Mock PostgreSQL backend for the xpg L1 slice.
##
## Speaks just enough of the PostgreSQL frontend/backend protocol
## (version 3.0) to exercise `pg.xsh` end to end on loopback:
## startup handshake (no password), simple Query, RowDescription /
## DataRow / CommandComplete / ReadyForQuery, ErrorResponse, and
## Terminate.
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
## - any other query -> EmptyQueryResponse, or a syntax error for
##   statements starting with `BAD`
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
      "X" => return Ok(())
      "P" => fail .Protocol("Parse is not supported by the mock (simple query only)")
      "B" => fail .Protocol("Bind is not supported by the mock (simple query only)")
      "D" => fail .Protocol("Describe is not supported by the mock (simple query only)")
      "E" => fail .Protocol("Execute is not supported by the mock (simple query only)")
      "S" => send_all(conn, ready_frame("I")?)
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
