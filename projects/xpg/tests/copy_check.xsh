##! Runs `reference/copy_steps.json` on a real server and compares with what pgx saw.

use src.copy

use src.pg

type Step = {op: Str, sql: Str, text: Str? = null, rows: Int? = null}

const STEPS = p"reference/copy_steps.json"

pure told(error: pg.PgError) -> Str {
  if let .Server {code, message, ..} = error { f"error {code} {message}" } else { f"other {error.message}" }
}

pure letter(conn: pg.PgConn) -> Str {
  match conn.transaction_status {
    pg.Idle => "status I"
    pg.InTransaction => "status T"
    pg.FailedTransaction => "status E"
  }
}

pure asides(conn: pg.PgConn) -> List[Str] {
  let notices = [
    f"notice {one.severity} {one.code} {one.message}|{one.detail ?? ""}|{one.hint ?? ""}" for one in conn.notices
  ]
  notices + [f"notification {one.channel}|{one.payload}" for one in conn.notifications]
}

pure generated(rows: Int) -> Str {
  let lines = collect {
    for i in range(1, rows + 1) {
      let cents = i % 100
      yield f"{i}\titem é {i * 7919 % 100003}\t{i % 500}.{if cents < 10 { "0" } else { "" }}{cents}\n"
    }
  }
  lines.join("")
}

type Ran = {conn: pg.PgConn, lines: List[Str]}

proc query(conn: pg.PgConn, sql: Str) -> Result[Ran, pg.PgError] {
  let done = pg.query_all(conn, sql)?
  let lines = collect {
    for result in done.results {
      for row in result.rows { yield "row " + [cell ?? "NULL" for cell in row].join("|") }

      yield f"tag {result.command_tag}"
    }
  }
  Ok(Ran(done.conn, lines))
}

proc receive(conn: pg.PgConn, sql: Str) -> Result[Ran, pg.PgError] {
  var under_way = copy.open_out(conn, sql)?
  var size = 0
  var parts = []
  loop {
    let piece = copy.read(under_way)?
    under_way = piece.copy
    size += piece.data.len()
    parts += [piece.data]
    if let tag = piece.tag {
      let digest = bytes.concat(parts).sha256()
      return Ok(Ran(under_way.conn, [f"tag {tag}, {size} bytes {digest.hex()}"]))
    }
  }
}

# Sends the data in pieces that end inside rows and characters.
proc give(conn: pg.PgConn, step: Step) -> Result[Ran, pg.PgError] {
  let under_way = copy.open_in(conn, step.sql)?
  let data = pg.text_bytes((step.text ?? "") + generated(step.rows ?? 0))?
  let cut = if data.len() > 100001 { 100001 } else { data.len() / 2 }
  copy.write(under_way, data[..cut])
  copy.write(under_way, data[cut..])
  let done = copy.finish(under_way)?
  Ok(Ran(done.conn, [f"tag {done.tag}"]))
}

## Compares the transcript with the table xpg_copies.
export proc check(port: Int) {
  var conn = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  let expected = [
    row[0] ?? "" for row in pg.query(conn, "SELECT line FROM xpg_copies ORDER BY n")?.result.rows
  ]
  assert expected.len() > 60
  let steps = json.read(STEPS)?.require(List[Step])?
  let lines = collect {
    for step in steps {
      yield f"{step.op} {step.sql}"
      let ran = match step.op {
        "query" => query(conn, step.sql)
        "out" => receive(conn, step.sql)
        "in" => give(conn, step)
        else => {
          let under_way = copy.open_in(conn, step.sql)?
          copy.write(under_way, pg.text_bytes(step.text ?? "")?)
          let left = copy.abort(under_way, "changed my mind")?
          Ok(Ran(left, ["error 57014 COPY from stdin failed: changed my mind"]))
        }
      }
      match ran {
        Ok(done) => {
          conn = done.conn
          yield @done.lines
          yield @asides(conn)
        }
        Err(error) => {
          yield told(error)
          # An empty query brings the transaction status up to date.
          conn = pg.query(conn, "")?.conn
        }
      }

      yield letter(conn)
    }
  }
  for i in range(lines.len()) {
    assert i < expected.len() and lines[i] == expected[i], f"line {i}: {lines[i]}, but pgx has {expected.get(i) ?? "nothing"}"
  }

  assert lines.len() == expected.len()
  own(conn)
  let _ = pg.close(conn)?
  print f"{steps.len()} COPY, notice and notification steps gave the {lines.len()} lines of pgx"
}

# What pgx has no counterpart for.
proc own(conn: pg.PgConn) {
  # Other statements, and a second one in the same request.
  for sql in ["SELECT 1", "", "COPY items FROM STDIN", "SELECT 1; COPY items TO STDOUT"] {
    assert copy.open_out(conn, sql) is Err(.Protocol {..}), sql
  }
  assert copy.open_in(conn, "COPY items TO STDOUT") is Err(.Protocol {..})
  let twice = copy.open_in(conn, "COPY items FROM STDIN; SELECT 1")?
  assert copy.finish(twice) is Err(.Protocol {..})

  # A long result is given up early, and the connection goes on.
  let long = copy.open_out(conn, "COPY (SELECT repeat('y', 1000) FROM generate_series(1, 200000)) TO STDOUT")?
  let first = copy.read(long)?
  assert first.tag == null and first.data.len() >= copy.PIECE and first.data.len() < 2 * copy.PIECE
  let after = copy.stop(first.copy)?
  assert pg.query(after, "SELECT 3")?.result.rows[0][0] == "3"

  # The first notices are kept, not all.
  let many = pg.query(after, "DO $$ BEGIN FOR i IN 1..300 LOOP RAISE NOTICE '%', i; END LOOP; END $$")?.conn
  assert many.notices.len() == pg.MAX_NOTICES and many.notices[0].message == "1"

  # Transactions.
  let open = pg.begin(many, isolation: .Serializable, read_only: true)?
  assert open.transaction_status == .InTransaction
  assert pg.begin(open) is Err(.Protocol {..})
  assert pg.query(open, "SHOW transaction_isolation")?.result.rows[0][0] == "serializable"
  assert pg.query(open, "CREATE TABLE never (i int4)") is Err(.Server {code: "25006", ..})
  assert pg.commit(open) is Err(.Server {code: "25P02", ..})
  let again = pg.begin(many)?
  let _ = pg.query(again, "DELETE FROM items")?
  let back = pg.rollback(again)?
  assert back.transaction_status == .Idle
  assert pg.query(back, "SELECT count(*) > 20000 FROM items")?.result.rows[0][0] == "t"
  let saved = pg.commit(pg.query(pg.begin(back, isolation: .RepeatableRead)?, "DELETE FROM items WHERE id > 1")?.conn)?
  assert pg.query(saved, "SELECT count(*) FROM items")?.result.rows[0][0] == "1"
}
