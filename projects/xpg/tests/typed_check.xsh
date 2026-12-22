##! Run reference/typed_steps.json against the disposable server and compare
##! each line with the transcript that the pgx oracle left in the table
##! xpg_transcript. Then check what this client refuses by itself.

use src.pg

use src.typed

type Step = {
  op: Str,
  name: Str?,
  sql: Str?,
  portal: Str?,
  types: List[Int]?,
  params: List[Str?]?,
  max: Int?,
}

type Run = {conn: pg.PgConn, lines: List[Str]}

type Stepped = {run: Run, state: State}

type State = {statements: Map[typed.Statement], portals: Map[typed.Portal]}

proc element(param: Str?) -> Result[typed.PgValue] {
  if let text = param {
    let kind = text.split(":")[0]
    let rest = text[kind.byte_len() + 1..]
    match kind {
      "bool" => .Boolean(rest == "t")
      "int2" => .Int2(rest as Int)
      "int4" => .Int4(rest as Int)
      "int8" => .Int8(rest as Int)
      "float4" => .Float4(bytes.unpack_float(rest.base64_decode()?, 0, "binary64", "big")?)
      "float8" => .Float8(bytes.unpack_float(rest.base64_decode()?, 0, "binary64", "big")?)
      "text" => .Text(rest)
      "bytea" => .Bytea(rest.base64_decode()?)
      "numeric" => .Numeric(rest)
      "date" => .Date(moment(rest)?)
      "timestamp" => .Timestamp(moment(rest)?)
      "timestamptz" => .Timestamptz(moment(rest)?)
      "uuid" => .Uuid(rest)
      "json" => .Json(rest)
      "jsonb" => .Jsonb(rest)
      else => fail f"unknown parameter kind {kind}"
    }
  } else {
    typed.SqlNull
  }
}

# An array is written as a JSON list of its elements.
proc parameter(param: Str?) -> Result[typed.PgValue] {
  if let text = param {
    if text.starts_with("array:") {
      let items = json.decode(text[6..])?.require(List[Str?])?
      return Ok(.Array([element(item)? for item in items]))
    }
  }

  element(param)
}

pure moment(text: Str) -> Result[typed.Moment] {
  match text {
    "infinity" => typed.Infinity
    "-infinity" => typed.NegativeInfinity
    else => .At(text as Int)
  }
}

pure moment_text(value: typed.Moment) -> Str {
  match value {
    typed.At(number) => f"{number}"
    typed.Infinity => "infinity"
    typed.NegativeInfinity => "-infinity"
  }
}

## Text of one value in the transcript.
export proc cell(value: typed.PgValue) -> Result[Str, Error] {
  match value {
    typed.SqlNull => "null"
    typed.Boolean(flag) => f"bool:{flag}"
    typed.Int2(number) => f"int2:{number}"
    typed.Int4(number) => f"int4:{number}"
    typed.Int8(number) => f"int8:{number}"
    typed.Float4(number) => f"float4:{bytes.pack_float(number, "binary32", "big")?.hex()}"
    typed.Float8(number) => f"float8:{bytes.pack_float(number, "binary64", "big")?.hex()}"
    typed.Text(text) => f"text:{bytes.from_text(text).base64()}"
    typed.Bytea(data) => f"bytea:{data.hex()}"
    typed.Numeric(text) => f"numeric:{text}"
    typed.Date(at) => f"date:{moment_text(at)}"
    typed.Timestamp(at) => f"timestamp:{moment_text(at)}"
    typed.Timestamptz(at) => f"timestamptz:{moment_text(at)}"
    typed.Uuid(text) => f"uuid:{text}"
    typed.Json(text) => f"json:{bytes.from_text(text).base64()}"
    typed.Jsonb(text) => f"jsonb:{bytes.from_text(text).base64()}"
    typed.Array(items) => f"array:[{[cell(item)? for item in items].join(",")}]"
  }
}

pure column_line(c: pg.Column) -> Str {
  f"column {c.name} oid={c.type_oid} size={c.type_size} modifier={c.type_modifier} table={c.table_oid != 0} attribute={c.attr_num} format={c.format_code}"
}

proc status_line(conn: pg.PgConn) -> Str {
  match conn.transaction_status {
    pg.Idle => "status I"
    pg.InTransaction => "status T"
    pg.FailedTransaction => "status E"
  }
}

proc error_line(failure: Error) -> Result[Str] {
  if let pg.PgError.Server {severity, code, message, detail, hint, position, schema, table, column, data_type, constraint} = failure {
    let extra = [
      detail ?? "-",
      hint ?? "-",
      f"{position ?? 0}",
      schema ?? "-",
      table ?? "-",
      column ?? "-",
      data_type ?? "-",
      constraint ?? "-",
    ]
    return Ok(f"error {severity} {code} {message}|{extra.join("|")}")
  }

  fail f"client error: {failure.message}"
}

proc batch_lines(batch: typed.Batch, with_columns: Bool) -> Result[Run] {
  let columns = if with_columns { [column_line(c) for c in batch.columns] } else { [] }
  let rows = [f"row {[cell(v)? for v in row].join(" ")}" for row in batch.rows]
  let end = if batch.suspended { "suspended" } else { f"done {batch.command_tag}" }
  Ok(Run(conn: batch.conn, lines: [@columns, @rows, end]))
}

# Start a process that cancels the next request once it sleeps.
proc canceler(conn: pg.PgConn) -> Result[ProcessHandle] {
  spawn run xsh tests/cancel_sleep.xsh ${conn.port} ${conn.backend_pid} ${conn.backend_key} ?
}

proc run_step(conn: pg.PgConn, state: State, step: Step) -> Result[Stepped] {
  var next = state
  let name = step.name ?? ""
  let sql = step.sql ?? ""
  let portal = step.portal ?? ""
  let max_rows = step.max ?? pg.MAX_EXTENDED_ROWS
  let params = [parameter(p)? for p in step.params ?? []]
  let ran = match step.op {
    "simple" => {
      let done = pg.query(conn, sql)?
      Run(conn: done.conn, lines: [f"done {done.result.command_tag}"])
    },
    "cancel" => {
      let other = canceler(conn)?
      let outcome = pg.query(conn, sql)
      assert (wait other?).ok
      let done = outcome?
      Run(conn: done.conn, lines: [f"done {done.result.command_tag}"])
    },
    "prepare" => {
      let done = typed.prepare(conn, name, sql, types: step.types ?? [])?
      next.statements[name] = done.statement
      let types = [f"{oid}" for oid in done.statement.param_types].join(" ")
      let columns = [column_line(c) for c in done.statement.columns]
      Run(conn: done.conn, lines: [f"parameters [{types}]", @columns])
    },
    "execute" => {
      batch_lines(typed.execute(conn, state.statements[name], params, max_rows)?, true)?
    },
    "open" => {
      let done = typed.open_portal(conn, state.statements[name], portal, params)?
      next.portals[portal] = done.portal
      Run(conn: done.conn, lines: [column_line(c) for c in done.portal.columns])
    },
    "fetch" => batch_lines(typed.fetch(conn, state.portals[portal], max_rows)?, false)?,
    "close_portal" => Run(conn: typed.close_portal(conn, state.portals[portal])?, lines: []),
    "close_statement" => Run(conn: typed.close_statement(conn, state.statements[name])?, lines: []),
    else => { fail f"unknown step {step.op}" },
  }
  Ok({run: ran, state: next})
}

proc transcript(port: Int, steps: List[Step]) -> Result[List[Str]] {
  var conn = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  var state = State(statements: {}, portals: {})
  var lines = []
  for i, step in steps {
    lines += [f"step {i} {step.op}"]
    match run_step(conn, state, step) {
      Ok(done) => {
        conn = done.run.conn
        state = done.state
        lines += done.run.lines
      }
      Err(failure) => {
        lines += [error_line(failure)?]
        conn = typed.refresh(conn)?
      }
    }

    lines += [status_line(conn)]
  }

  lines
}

proc copy_refused(result: Result[Any, pg.PgError]) {
  if let Err(pg.PgError.Protocol {message}) = result {
    assert message == "COPY is not supported"
  } else {
    fail "expected that COPY is refused"
  }
}

# COPY on every path. The server fails some after it has asked for data.
# The answers after each must belong to the questions.
proc copies(start: pg.PgConn, pair: typed.Statement) -> Result[pg.PgConn] {
  var conn = pg.query(start, "CREATE TEMP VIEW shown AS SELECT 1 AS n")?.conn
  for i, sql in ["COPY shown FROM STDIN", "COPY copied FROM STDIN", "COPY copied TO STDOUT"] {
    let statement = typed.prepare(conn, f"copy{i}", sql)?.statement
    copy_refused(typed.execute(conn, statement, [], 1))
    copy_refused(pg.query(conn, sql))
    copy_refused(pg.query_params(conn, sql, [], 1))

    for n in [i * 2, i * 2 + 1] {
      let values = [typed.Int4(n), typed.Text(sql)]
      assert typed.execute(conn, pair, values, 1)?.rows == [values]
      assert pg.query(conn, f"SELECT {n}")?.result.rows[0][0] == f"{n}"
    }
  }

  # A portal that took over the name of another one.
  conn = pg.query(conn, "BEGIN")?.conn
  let old = typed.open_portal(conn, typed.prepare(conn, "old", "SELECT 1::int8 AS n")?.statement, "p", [])?.portal
  conn = typed.close_portal(conn, old)?
  let new = typed.open_portal(conn, typed.prepare(conn, "new", "SELECT 1::float8 AS n")?.statement, "p", [])?.portal
  assert typed.fetch(conn, old, 1) is Err(pg.PgError.Protocol {..})
  assert typed.fetch(conn, new, 1)?.rows == []
  pg.query(conn, "ROLLBACK")?.conn
}

# Text and error text from a database with another encoding. The client asks
# for UTF-8, and the server refuses to send anything else.
proc assert_encoding(port: Int, encoding: Str, expected: Str) {
  let name = f"xpg_{encoding.lower()}"
  let admin = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  let dropped = pg.query(admin, f"DROP DATABASE IF EXISTS {name}")?.conn
  let created = pg.query(dropped, f"CREATE DATABASE {name} ENCODING '{encoding}' TEMPLATE template0")?.conn
  let conn = pg.connect("127.0.0.1", port, "xpg", name)?
  let bad = typed.prepare(conn, "bad", "SELECT chr(233)::int4")
  let failure = if let Ok(made) = bad { typed.execute(conn, made.statement, [], 1) } else { fail "Parse failed" }
  if let Err(pg.PgError.Server {code, message, ..}) = failure {
    assert f"{code} {message}" == expected
  } else {
    fail "expected a server error"
  }

  let one = typed.prepare(conn, "one", "SELECT length($1::text)")?.statement
  assert typed.execute(conn, one, [.Text("abc")], 1)?.rows == [[typed.Int4(3)]]
  for ended in [conn, created] { let _ = pg.close(ended)? }
}

# A reply over the limit is dropped, and the answers after it belong to the
# questions. `query` has no row limit, so this one bounds it.
proc reply_limits(start: pg.PgConn) -> Result[pg.PgConn] {
  var conn = start
  for sql in [
    "SELECT repeat('x', 1000000) FROM generate_series(1, 80)",
    "SELECT repeat('x', 10000000) FROM generate_series(1, 3); SELECT repeat('y', 10000000) FROM generate_series(1, 4)",
  ] {
    if let Err(pg.PgError.Protocol {message}) = pg.query_all(conn, sql) {
      assert message == "reply exceeds the limit of 67108864 bytes"
    } else {
      fail "expected that the reply is refused"
    }

    conn = typed.refresh(conn)?
    assert pg.query(conn, "SELECT 'next'")?.result.rows[0][0] == "next"
  }

  # The server has still run every statement. A caller can lower the limit.
  conn = pg.query(conn, "CREATE TEMP TABLE kept (n int4)")?.conn
  let both = "INSERT INTO kept VALUES (1); SELECT repeat('x', 5000); INSERT INTO kept VALUES (2)"
  # A row without a column has a body of two bytes, but it costs memory too.
  assert pg.query(conn, "SELECT FROM generate_series(1, 5000)", max_reply: 1000000) is Err(pg.PgError.Protocol {..})
  assert pg.query(conn, "SELECT FROM generate_series(1, 1000)", max_reply: 1000000)?.result.rows.len() == 1000
  assert pg.query_all(conn, both, max_reply: 5000) is Err(pg.PgError.Protocol {..})
  assert pg.query(conn, "SELECT count(*) FROM kept")?.result.rows[0][0] == "2"
  assert pg.query_all(conn, both, max_reply: 7000)?.results.len() == 3
  for limit in [0, pg.MAX_REPLY + 1] {
    assert pg.query(conn, "SELECT 1", max_reply: limit) is Err(pg.PgError.Protocol {..})
  }

  conn
}

# Cancel through each kind of request, and with a wrong key. The transcript
# compares the errors and the transaction status with pgx.
proc cancels(start: pg.PgConn) -> Result[pg.PgConn] {
  var conn = pg.query(start, "BEGIN")?.conn
  let sleep = typed.prepare(
    conn,
    "sleep",
    "SELECT i, pg_sleep(CASE WHEN i > 3 THEN 60 ELSE 0 END)::text FROM generate_series(1, 5) AS i",
  )?
  let portal = typed.open_portal(sleep.conn, sleep.statement, "sleepy", [])?
  conn = portal.conn
  assert typed.fetch(conn, portal.portal, 3)?.rows.len() == 3
  let other = canceler(conn)?
  assert typed.fetch(conn, portal.portal, 3) is Err(pg.PgError.Server {code: "57014", ..})
  assert (wait other?).ok
  conn = typed.refresh(conn)?
  assert conn.transaction_status == .FailedTransaction
  conn = pg.query(conn, "ROLLBACK")?.conn

  # A time limit cancels from this process. The next request is not hit.
  let started = time.monotonic()?
  for _ in range(5) {
    assert pg.query(conn, "SELECT pg_sleep(60)", cancel_after: 50ms) is Err(pg.PgError.Server {code: "57014", ..})
    assert pg.query(conn, "SELECT pg_sleep(0.02)::text, 'done'")?.result.rows[0][1] == "done"
    assert typed.execute(conn, sleep.statement, [], 10, cancel_after: 50ms) is Err(pg.PgError.Server {code: "57014", ..})
  }

  assert time.monotonic()? - started < 20000000000
  assert pg.query(conn, "SELECT pg_sleep(0.05)::text, 'in time'", cancel_after: 30s)?.result.rows[0][1] == "in time"
  # Rows that keep coming do not hold the cancel back. These 40 MB are more
  # than the sockets hold, so the server is still sending them. A reply that
  # first passes `max_reply` fails with that.
  let streamed = "SELECT repeat('x', 1000) FROM generate_series(1, 40000)"
  assert pg.query(conn, streamed, cancel_after: 50ms) is Err(pg.PgError.Server {code: "57014", ..})
  assert pg.query(conn, "SELECT 'next'")?.result.rows[0][0] == "next"
  assert pg.query(conn, streamed, max_reply: 1000, cancel_after: 50ms) is Err(pg.PgError.Protocol {..})
  assert pg.query(conn, "SELECT 'next'")?.result.rows[0][0] == "next"

  # Also when the limit is over at once.
  for _ in range(20) {
    match pg.query(conn, "SELECT 'soon'", cancel_after: 0ms) {
      Ok(done) => assert done.result.rows[0][0] == "soon"
      Err(pg.PgError.Server {code, ..}) => assert code == "57014"
      else => fail "expected the row or a cancel"
    }

    assert pg.query(conn, "SELECT pg_sleep(0.002)::text, 'next'")?.result.rows[0][1] == "next"
  }

  # A NUL would let a user name add settings to the startup packet.
  assert pg.connect("127.0.0.1", conn.port, "xpg\0application_name\0x", "postgres") is Err(pg.PgError.Protocol {..})

  # Neither a wrong key nor a cancel without a request has an effect.
  let key = pg.cancel_key(conn)
  pg.cancel({...key, key: key.key - 1})
  pg.cancel(key)
  time.sleep(50ms)
  assert pg.query(conn, "SELECT pg_sleep(0.1)::text, 'done'")?.result.rows[0][1] == "done"
  assert pg.cancel({...key, pid: 0}) is Err(pg.PgError.Protocol {..})
  assert pg.cancel({...key, port: 1}) is Err(pg.PgError.Io {..})

  # A cancel that cannot be sent closes the connection.
  let lost = pg.connect("127.0.0.1", conn.port, "xpg", "postgres")?
  assert pg.query({...lost, port: 1}, "SELECT pg_sleep(1)", cancel_after: 10ms) is Err(pg.PgError.Io {..})
  assert pg.query(lost, "SELECT 1") is Err(pg.PgError.Io {..})
  conn
}

type Refused = {name: Str, values: List[typed.PgValue]}

# Values that the client refuses before it sends them, and arrays that it
# cannot hold. The connection stays in step after both.
proc value_refusals(conn: pg.PgConn) {
  let cases = [
    Refused(
      name: "date",
      values: [
        .Date(.At(-2451546)),
        .Date(.At(2145031949)),
        .Timestamp(.At(0)),
      ],
    ),
    Refused(
      name: "timestamp",
      values: [
        .Timestamp(.At(-211813488000000001)),
        .Timestamp(.At(9223371331200000000)),
        .Timestamptz(.At(0)),
      ],
    ),
    Refused(name: "float4", values: [.Float4(3.5e38), .Float4(1e-46), .Float8(1.0)]),
    Refused(
      name: "uuid",
      values: [
        .Uuid(""),
        .Uuid("80123456789abcdef0123456789abcde"),
        .Uuid("80123456-789a-bcde-f012-3456789abcdg"),
      ],
    ),
    Refused(name: "json", values: [.Json("\"\0\""), .Jsonb("1"), .Text("1")]),
    Refused(name: "int4[]", values: [.Array([.Int8(1)]), .Array([.Array([])]), .Int4(1)]),
  ]
  for {name, values} in cases {
    let made = typed.prepare(conn, f"refuse {name}", f"SELECT $1::{name}")?.statement
    for value in values {
      assert typed.execute(conn, made, [value], 1) is Err(pg.PgError.Protocol {..}), f"{name} {cell(value)?}"
    }

    assert typed.execute(conn, made, [typed.SqlNull], 1)?.rows == [[typed.SqlNull]]
  }

  for i, array in ["'{{1,2},{3,4}}'::int4[]", "'[0:1]={1,2}'::int4[]"] {
    let made = typed.prepare(conn, f"array {i}", f"SELECT {array}")?.statement
    assert typed.execute(conn, made, [], 1) is Err(pg.PgError.Protocol {..})
  }

  # Below and above the range, and for the same number the server agrees.
  assert pg.query(conn, "SELECT date '4714-11-23 BC'") is Err(pg.PgError.Server {code: "22008", ..})
  assert pg.query(conn, "SELECT date '5874898-01-01'") is Err(pg.PgError.Server {code: "22008", ..})
}

# The client refuses these itself, and the connection must stay usable.
proc refusals(start: pg.PgConn, port: Int) {
  var conn = start
  let clock = typed.prepare(conn, "clock", "SELECT age(now()), $1::interval")?
  assert clock.statement.param_types == [1186]
  assert typed.execute(conn, clock.statement, [typed.SqlNull], 1) is Err(pg.PgError.Protocol {..})

  let pair = typed.prepare(conn, "pair", "SELECT $1::int4 AS n, $2::text AS t")?.statement
  for params in [
    [],
    [typed.Int4(1)],
    [typed.Int4(1), typed.Text("a"), typed.SqlNull],
    [typed.Int8(1), typed.Text("a")],
    [typed.Int4(2147483648), typed.Text("a")],
    [typed.Int4(1), typed.Text("a\0b")],
  ] {
    assert typed.execute(conn, pair, params, 1) is Err(pg.PgError.Protocol {..})
  }

  let good = [typed.Int4(1), typed.Text("")]
  for limit in [-1, 0, pg.MAX_EXTENDED_ROWS + 1] {
    assert typed.execute(conn, pair, good, limit) is Err(pg.PgError.Protocol {..})
  }

  assert typed.open_portal(conn, pair, "p", good) is Err(pg.PgError.Protocol {..})
  assert typed.prepare(conn, "", "SELECT 1") is Err(pg.PgError.Protocol {..})

  # These reach the server, which answers with COPY or with too much data.
  conn = pg.query(conn, "CREATE TEMP TABLE copied (n int4)")?.conn
  conn = pg.query(conn, "BEGIN")?.conn
  let output = typed.prepare(conn, "output", "COPY copied TO STDOUT")?.statement
  copy_refused(typed.execute(conn, output, [], 1))
  conn = typed.refresh(conn)?
  assert conn.transaction_status == .InTransaction
  let input = typed.prepare(conn, "input", "COPY copied FROM STDIN")?.statement
  copy_refused(typed.execute(conn, input, [], 1))
  conn = typed.refresh(conn)?
  assert conn.transaction_status == .FailedTransaction
  conn = pg.query(conn, "ROLLBACK")?.conn
  conn = copies(conn, pair)?
  conn = reply_limits(conn)?
  conn = cancels(conn)?
  value_refusals(conn)
  assert_encoding(port, "LATIN1", "22P02 invalid input syntax for type integer: \"é\"")
  assert_encoding(port, "SQL_ASCII", "22021 invalid byte sequence for encoding \"UTF8\": 0xe9 0x22")
  let big = typed.prepare(conn, "big", "SELECT repeat('x', 16000000) FROM generate_series(1, 5)")?.statement
  assert typed.execute(conn, big, [], 5) is Err(pg.PgError.Protocol {..})

  # One message over 16 MiB ends the connection, also after another refusal.
  let ended = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  let sizes = "SELECT repeat('x', CASE WHEN i < 6 THEN 16000000 ELSE 17000000 END) FROM generate_series(1, 6) AS i"
  let huge = typed.prepare(ended, "huge", sizes)?.statement
  assert typed.execute(ended, huge, [], 10) is Err(pg.PgError.Closed {..})
  assert typed.refresh(ended) is Err(_)

  let last = typed.execute(conn, pair, good, 1)?
  assert last.suspended and last.rows == [good]
  let closed = pg.close(last.conn)?
  assert typed.execute(closed, pair, good, 1) is Err(pg.PgError.Closed {..})

  # The server drops this connection. The reset can overtake its last message.
  let doomed = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  let kill = typed.prepare(doomed, "kill", "SELECT pg_terminate_backend(pg_backend_pid())")?.statement
  match typed.execute(doomed, kill, [], 1) {
    Err(pg.PgError.Server {code, ..}) => assert code == "57P01"
    Err(pg.PgError.Io {..}) => {}
    else => fail "expected the connection to end"
  }

  assert typed.refresh(doomed) is Err(pg.PgError.Io {..})
}

## Compare the transcripts and check the refusals.
export proc check(port: Int) -> Result[Unit, Error] {
  let steps = json.decode(p"reference/typed_steps.json".read_text()?)?.require(List[Step])?
  let actual = transcript(port, steps)?
  let conn = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  let stored = pg.query(conn, "SELECT line FROM xpg_transcript ORDER BY n")?
  let expected = [row[0] ?? "" for row in stored.result.rows]
  for i, line in actual {
    let wanted = if i < expected.len() { expected[i] } else { "nothing" }
    if line != wanted { fail f"line {i} differs\n pgx {wanted}\n xsh {line}" }
  }

  assert actual.len() == expected.len() and ! actual.is_empty()
  refusals(stored.conn, port)
  print f"{actual.len()} transcript lines from {steps.len()} steps equal pgx"
}
