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

proc parameter(param: Str?) -> Result[typed.PgValue] {
  if let text = param {
    let kind = text.split(":")[0]
    let rest = text[kind.byte_len() + 1..]
    match kind {
      "bool" => .Boolean(rest == "t")
      "int2" => .Int2(rest as Int)
      "int4" => .Int4(rest as Int)
      "int8" => .Int8(rest as Int)
      "float8" => .Float8(bytes.unpack_float(rest.base64_decode()?, 0, "binary64", "big")?)
      "text" => .Text(rest)
      "bytea" => .Bytea(rest.base64_decode()?)
      "numeric" => .Numeric(rest)
      else => fail f"unknown parameter kind {kind}"
    }
  } else {
    typed.SqlNull
  }
}

proc cell(value: typed.PgValue) -> Result[Str] {
  match value {
    typed.SqlNull => "null"
    typed.Boolean(flag) => f"bool:{flag}"
    typed.Int2(number) => f"int2:{number}"
    typed.Int4(number) => f"int4:{number}"
    typed.Int8(number) => f"int8:{number}"
    typed.Float8(number) => f"float8:{bytes.pack_float(number, "binary64", "big")?.hex()}"
    typed.Text(text) => f"text:{bytes.from_text(text).base64()}"
    typed.Bytea(data) => f"bytea:{data.hex()}"
    typed.Numeric(text) => f"numeric:{text}"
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

# The client refuses these itself, and the connection must stay usable.
proc refusals(start: pg.PgConn, port: Int) {
  var conn = start
  let clock = typed.prepare(conn, "clock", "SELECT now(), $1::timestamptz")?
  assert clock.statement.param_types == [1184]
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
