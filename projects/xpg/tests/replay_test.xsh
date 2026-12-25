##! Errors leave a connection in step with the server or closed.
##!
##! `replay_server.xsh` plays the server side, so these tests fix the exact
##! order of replies. `typed_check.xsh` asks the pinned server for the same
##! cases where it can produce them.

use src.copy

use src.pg

use src.pool

use src.typed

type Step = {after: Str, send: Str, split: Int}

type TestCtx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Backend = {child: ProcessHandle, dir: Path, conn: pg.PgConn}

# Process 7 with the key 9.
const KEY = b"\0\0\0\x07\0\0\0\t"

const RAISED = b"SNOTICE\0VNOTICE\0C00000\0Mhalfway\0Hgo on\0\0"

const NOT_UTF8 = b"SERROR\0VERROR\0C22P02\0Mbad \xe9\0\0"

pure message(kind: Str, body = b"") -> Result[Bytes, pg.PgError] {
  pg.framed_message(kind, body)
}

pure step(after: Str, frames: List[Bytes], split = 0) -> Step {
  Step(after:, send: bytes.concat(frames).base64(), split:)
}

# RowDescription of one column n.
pure described(format: Int, oid = 23) -> Result[Bytes, pg.PgError] {
  message(
    "T",
    bytes.concat([b"\0\x01n\0", b"\0\0\0\0\0\0", pg.i32_bytes(oid)?, b"\0\x04\xff\xff\xff\xff", pg.i16_bytes(format)?]),
  )
}

pure row(data: Bytes) -> Result[Bytes, pg.PgError] {
  message("D", bytes.concat([b"\0\x01", pg.i32_bytes(data.len())?, data]))
}

pure server_error(severity: Str) -> Result[Bytes, pg.PgError] {
  message("E", pg.text_bytes(f"S{severity}\0V{severity}\0C55000\0Mrefused\0\0")?)
}

pure ready() -> Result[Bytes, pg.PgError] {
  message("Z", b"I")
}

# Replies to one simple query and to one execute that return the number.
pure simple(number: Str) -> Result[Step, pg.PgError] {
  step("Q", [described(0)?, row(pg.text_bytes(number)?)?, message("C", b"SELECT 1\0")?, ready()?])
}

pure executed(number: Int) -> Result[Step, pg.PgError] {
  step(
    "S",
    [
      message("2")?,
      described(1)?,
      row(pg.i32_bytes(number)?)?,
      message("C", b"SELECT 1\0")?,
      ready()?,
    ],
  )
}

proc replay(ctx: TestCtx, steps: List[Step], name = "one") -> Result[Backend] {
  let dir = ctx.temp_root / fp"{name}"
  dir.mkdir()
  let greeting = step("", [message("R", b"\0\0\0\0")?, message("K", KEY)?, ready()?])
  (dir / p"script.json").write(json.encode([greeting, @steps])?)
  let child = spawn run ${ctx.xsh_bin} ${ctx.core_dir / p"tests/replay_server.xsh"} ${dir} ?
  let port_file = dir / p"port.txt"
  for _ in range(500) {
    break when port_file.exists() and port_file.read_text()?.ends_with("\n")

    time.sleep(10ms)
  }

  let port = port_file.read_text()?.trim() as Int
  Ok(Backend(child:, dir:, conn: pg.connect("127.0.0.1", port, "xpg", "db")?))
}

# What the server read, once the client has closed the connection.
proc seen(backend: Backend) -> Result[List[Str]] {
  let _ = pg.close(backend.conn)
  let done = wait backend.child?
  assert done.ok
  (backend.dir / p"seen.txt").read_text()?.split("\n")
}

const ONE = typed.Statement(name: "one", param_types: [], columns: [])

proc ask(conn: pg.PgConn) -> Result[List[List[typed.PgValue]], pg.PgError] {
  typed.execute(conn, ONE, [], 10)?.rows
}

proc protocol_error(result: Result[Any, pg.PgError], expected: Str) {
  if let Err(pg.PgError.Protocol {message: found}) = result {
    assert found == expected
  } else {
    test.fail(f"expected the refusal {expected}")
  }
}

# The next answers belong to the next questions.
proc assert_in_step(conn: pg.PgConn) {
  assert ask(conn)? == [[typed.Int4(1)]]
  assert ask(conn)? == [[typed.Int4(2)]]
}

test connect_asks_for_utf8 { |ctx|
  let backend = replay(ctx, [])?
  let startup = b"\0\x03\0\0user\0xpg\0database\0db\0client_encoding\0UTF8\0\0"
  assert seen(backend)? == ["startup " + startup.hex(), "X"]
}

test copy_in_that_fails_at_once_answers_every_sync { |ctx|
  let backend = replay(
    ctx,
    [
      step(
        "S",
        [
          message("2")?,
          message("n")?,
          message("G", b"\0\0\0")?,
          server_error("ERROR")?,
          ready()?,
        ],
      ),
      step("S", [ready()?]),
      step("S", [message("3")?, ready()?]),
      executed(1)?,
      executed(2)?,
    ],
  )?
  protocol_error(typed.execute(backend.conn, ONE, [], 10), "COPY is not supported")
  assert_in_step(backend.conn)
  assert seen(backend)?[1..9] == ["B", "D", "E", "S", "f", "S", "C", "S"]
}

test copy_in_that_waits_ignores_the_first_sync { |ctx|
  let backend = replay(
    ctx,
    [
      step("S", [message("2")?, message("n")?, message("G", b"\0\0\0")?]),
      step("S", [server_error("ERROR")?, ready()?]),
      step("S", [message("3")?, ready()?]),
      executed(1)?,
      executed(2)?,
    ],
  )?
  protocol_error(pg.query_params(backend.conn, "COPY t FROM STDIN", [], 10), "COPY is not supported")
  assert_in_step(backend.conn)
  let _ = seen(backend)?
}

test copy_through_simple_query_is_drained { |ctx|
  let backend = replay(
    ctx,
    [
      step("Q", [message("G", b"\0\0\0")?]),
      step("f", [server_error("ERROR")?, ready()?]),
      simple("1")?,
      step("Q", [message("G", b"\0\0\0")?, server_error("ERROR")?, ready()?]),
      simple("2")?,
      step(
        "Q",
        [
          message("H", b"\0\0\0")?,
          message("d", b"1\n")?,
          message("c")?,
          message("C", b"COPY 1\0")?,
          ready()?,
        ],
      ),
      simple("3")?,
    ],
  )?
  for answer in ["1", "2", "3"] {
    protocol_error(pg.query(backend.conn, "COPY"), "COPY is not supported")
    assert pg.query(backend.conn, "SELECT")?.result.rows[0][0] == answer
  }

  assert seen(backend)?[1..] == ["Q", "f", "Q", "Q", "f", "Q", "Q", "Q", "X"]
}

test copy_out_is_refused_by_name { |ctx|
  let copied = step(
    "S",
    [
      message("2")?,
      message("n")?,
      message("H", b"\0\0\0")?,
      message("d", b"1\n")?,
      message("c")?,
      message("C", b"COPY 1\0")?,
      ready()?,
    ],
  )
  let backend = replay(ctx, [copied, copied, executed(1)?, executed(2)?])?
  protocol_error(typed.execute(backend.conn, ONE, [], 10), "COPY is not supported")
  protocol_error(pg.query_params(backend.conn, "COPY", [], 10), "COPY is not supported")
  assert_in_step(backend.conn)
  let _ = seen(backend)?
}

test errors_that_do_not_parse_are_drained { |ctx|
  let latin = [message("E", NOT_UTF8)?, ready()?]
  let backend = replay(
    ctx,
    [
      step("S", latin),
      step("Q", latin),
      step("S", latin),
      step("S", [message("E", b"SERR")?, ready()?]),
      executed(1)?,
      executed(2)?,
    ],
  )?
  let conn = backend.conn
  for failure in [
    if let Err(e) = ask(conn) { e } else { fail "expected an error" },
    if let Err(e) = pg.query(conn, "SELECT") { e } else { fail "expected an error" },
    if let Err(e) = pg.query_params(conn, "SELECT", [], 1) { e } else { fail "expected an error" },
  ] {
    if let pg.PgError.Server {code, message: found, ..} = failure {
      assert code == "22P02"
      assert found == "bad �"
    } else {
      test.fail("expected a server error")
    }
  }

  protocol_error(ask(conn), "unterminated cstr")
  assert_in_step(conn)
  let _ = seen(backend)?
}

test a_lost_place_closes_the_connection { |ctx|
  let too_long = b"D\x01\x03fh"
  for i, frames in [
    [message("H", b"\0\0\0")?, too_long],
    [message("w")?, ready()?],
    [message("Z", b"?")?],
    [message("D")?, b"D\0\0\0\x03"],
  ] {
    let backend = replay(ctx, [step("S", frames), executed(1)?], name: f"{i}")?
    assert ask(backend.conn) is Err(pg.PgError.Closed {..}), f"case {i}"
    assert ask(backend.conn) is Err(_), f"case {i}"
    assert pg.query(backend.conn, "SELECT") is Err(_), f"case {i}"
    assert pg.close(backend.conn) is Err(pg.PgError.Closed {..}), f"case {i}"
    let _ = wait backend.child
  }
}

test a_fatal_error_closes_the_connection { |ctx|
  let backend = replay(ctx, [step("S", [server_error("FATAL")?]), executed(1)?])?
  if let Err(pg.PgError.Server {severity, code, ..}) = ask(backend.conn) {
    assert [severity, code] == ["FATAL", "55000"]
  } else {
    test.fail("expected a server error")
  }

  assert ask(backend.conn) is Err(_)
  assert typed.refresh(backend.conn) is Err(_)
  let _ = wait backend.child
}

test text_columns_are_refused { |ctx|
  let backend = replay(
    ctx,
    [
      step("S", [message("2")?, described(0)?, row(b"1234")?, message("C", b"SELECT 1\0")?, ready()?]),
      executed(1)?,
      executed(2)?,
    ],
  )?
  protocol_error(ask(backend.conn), "column n is not in binary format")
  assert_in_step(backend.conn)
  let _ = seen(backend)?
}

test suspension_needs_the_requested_rows { |ctx|
  let suspended = step(
    "S",
    [
      message("2")?,
      described(1)?,
      row(pg.i32_bytes(7)?)?,
      message("s")?,
      ready()?,
    ],
  )
  let backend = replay(ctx, [suspended, suspended, executed(1)?, executed(2)?])?
  assert typed.execute(backend.conn, ONE, [], 1)?.suspended
  protocol_error(typed.execute(backend.conn, ONE, [], 2), "invalid suspension")
  assert_in_step(backend.conn)
  let _ = seen(backend)?
}

test a_portal_bound_again_is_refused { |ctx|
  let fetched = [row(pg.i32_bytes(7)?)?, message("C", b"SELECT 1\0")?, ready()?]
  let backend = replay(
    ctx,
    [
      step("S", [described(1)?, @fetched]),
      step("S", [described(1, oid: 25)?, @fetched]),
      executed(1)?,
      executed(2)?,
    ],
  )?
  let columns = pg.parse_row_description(described(1)?.slice(5, 22))?
  let portal = typed.Portal(name: "p", columns:)
  assert typed.fetch(backend.conn, portal, 1)?.rows == [[typed.Int4(7)]]
  protocol_error(typed.fetch(backend.conn, portal, 1), "portal p was bound again with other columns")
  assert_in_step(backend.conn)
  let _ = seen(backend)?
}

# The whole reply waits at the client, so a read never has to wait. The
# server takes a cancel only after it, and the call ends without that.
test a_reply_that_keeps_coming_does_not_hold_back_the_cancel { |ctx|
  let rows = row(b"1234567").repeat(5000)?
  let backend = replay(
    ctx,
    [
      step("Q", [described(0)?, rows, message("C", b"SELECT 5000\0")?, ready()?]),
      step("cancel", []),
      simple("2")?,
    ],
  )?
  assert pg.query(backend.conn, "SELECT", cancel_after: 20ms)?.result.rows.len() == 5000
  assert pg.query(backend.conn, "SELECT", cancel_after: 30s)?.result.rows[0][0] == "2"
  let request = pg.cancel_message(7, 9)?.hex()
  assert seen(backend)?[1..] == ["Q", f"cancel {request}", "Q", "X"]
}

test a_message_header_may_arrive_in_two_parts { |ctx|
  let reply = [described(0)?, row(b"1")?, message("C", b"SELECT 1\0")?, ready()?]
  let backend = replay(
    ctx,
    [
      step("Q", reply, split: i / 2 + 1)
      for i in range(12)
    ],
  )?
  for _ in range(6) {
    assert pg.query(backend.conn, "SELECT", cancel_after: 30s)?.result.rows[0][0] == "1"
    assert pg.query(backend.conn, "SELECT")?.result.rows[0][0] == "1"
  }

  let _ = seen(backend)?
}

test a_result_needs_its_description_and_its_completion { |ctx|
  let done = message("C", b"SELECT 1\0")?
  let backend = replay(
    ctx,
    [
      step("Q", [described(0)?, row(b"1")?, ready()?]),
      step("Q", [described(0)?, ready()?]),
      step("Q", [described(0)?, row(b"1")?, done, described(0)?, ready()?]),
      step("Q", [described(0)?, row(b"1")?, described(0)?, row(b"2")?, done, ready()?]),
      step("Q", [described(0)?, row(b"1")?, message("I")?, ready()?]),
      step("Q", [message("D", b"\0\0")?, done, ready()?]),
      step("Q", [ready()?]),
      step("Q", [message("I")?, ready()?]),
      step("Q", [message("C", b"BEGIN\0")?, described(0)?, done, ready()?]),
      simple("3")?,
    ],
  )?
  let conn = backend.conn
  for expected in [
    "missing CommandComplete",
    "missing CommandComplete",
    "missing CommandComplete",
    "missing CommandComplete",
    "missing CommandComplete",
    "DataRow without RowDescription",
    "missing CommandComplete",
  ] {
    protocol_error(pg.query_all(conn, "SELECT"), expected)
  }

  assert pg.query_all(conn, "")?.results == []
  assert [r.command_tag for r in pg.query_all(conn, "BEGIN; SELECT")?.results] == ["BEGIN", "SELECT 1"]
  assert pg.query(conn, "SELECT")?.result.rows[0][0] == "3"
  let _ = seen(backend)?
}

pure tagged(tag: Str, status = b"I") -> Result[Step, pg.PgError] {
  step("Q", [message("C", pg.text_bytes(tag + "\0")?)?, message("Z", status)?])
}

test copy_out_gives_the_data_and_what_was_said_meanwhile { |ctx|
  let backend = replay(
    ctx,
    [
      step(
        "Q",
        [
          message("N", RAISED)?,
          message("H", b"\0\0\x02\0\0\0\0")?,
          message("d", b"1\ta\n")?,
          message("A", b"\0\0\0\x09news\0ready\0")?,
          message("d", b"2\t\\N\n")?,
          message("c")?,
          message("C", b"COPY 2\0")?,
          ready()?,
        ],
      ),
      executed(1)?,
      executed(2)?,
    ],
  )?
  let begun = copy.open_out(backend.conn, "COPY t TO STDOUT")?
  assert begun.columns == 2 and ! begun.binary
  let piece = copy.read(begun)?
  assert piece.data == b"1\ta\n2\t\\N\n" and piece.tag == "COPY 2"
  let conn = piece.copy.conn
  assert conn.notices == [pg.Notice(severity: "NOTICE", code: "00000", message: "halfway", detail: null, hint: "go on")]
  assert conn.notifications == [pg.Notification(pid: 9, channel: "news", payload: "ready")]
  assert_in_step(conn)
}

test a_copy_out_that_breaks_off_is_an_error { |ctx|
  let backend = replay(
    ctx,
    [
      step("Q", [message("H", b"\0\0\x01\0\0")?, message("d", b"1\n")?, server_error("ERROR")?, ready()?]),
      executed(1)?,
      executed(2)?,
      step("Q", [message("H", b"\0\0\x01\0\0")?, message("d", b"1\n")?, message("D", b"\0\0")?]),
    ],
  )?
  assert copy.read(copy.open_out(backend.conn, "COPY t TO STDOUT")?) is Err(.Server {code: "55000", ..})
  assert_in_step(backend.conn)
  # A row outside a result loses the place in the stream.
  assert copy.read(copy.open_out(backend.conn, "COPY t TO STDOUT")?) is Err(.Closed {..})
  assert pg.query(backend.conn, "SELECT 1") is Err(_)
}

test copy_in_sends_the_data_and_waits_for_the_verdict { |ctx|
  let backend = replay(
    ctx,
    [
      step("Q", [message("G", b"\0\0\x01\0\0")?]),
      step("c", [message("C", b"COPY 1\0")?, ready()?]),
      step("Q", [message("G", b"\0\0\x01\0\0")?]),
      step("c", [server_error("ERROR")?, ready()?]),
      step("Q", [message("G", b"\0\0\x01\0\0")?]),
      step("f", [server_error("ERROR")?, ready()?]),
      step("Q", [message("I")?, ready()?]),
    ],
  )?
  let first = copy.open_in(backend.conn, "COPY t FROM STDIN")?
  copy.write(first, b"x".repeat(70000)?)
  copy.write(first, b"\n")
  assert copy.finish(first)?.tag == "COPY 1"
  let second = copy.open_in(backend.conn, "COPY t FROM STDIN")?
  assert copy.finish(second) is Err(.Server {code: "55000", ..})
  let third = copy.open_in(backend.conn, "COPY t FROM STDIN")?
  assert copy.abort(third, "no more")?.transaction_status == .Idle
  assert seen(backend)?[1..] == ["Q", "d", "d", "d", "c", "Q", "c", "Q", "f", "Q", "X"]
}

test a_commit_that_rolled_back_is_an_error { |ctx|
  let backend = replay(
    ctx,
    [
      tagged("BEGIN", status: b"T")?,
      tagged("COMMIT")?,
      tagged("BEGIN", status: b"T")?,
      tagged("ROLLBACK")?,
      tagged("BEGIN", status: b"T")?,
      tagged("ROLLBACK")?,
    ],
  )?
  let open = pg.begin(backend.conn)?
  assert pg.begin(open) is Err(.Protocol {..})
  let saved = pg.commit(open)?
  assert saved.transaction_status == .Idle
  assert pg.commit(pg.begin(saved)?) is Err(.Server {code: "25P02", ..})
  assert pg.rollback(pg.begin(saved)?)?.transaction_status == .Idle
}

test a_pool_resets_a_connection_or_drops_it { |ctx|
  let backend = replay(
    ctx,
    [
      step("Q", [message("I")?, ready()?]),
      tagged("ROLLBACK")?,
      tagged("DISCARD ALL")?,
      step("Q", [message("I")?, ready()?]),
      tagged("ROLLBACK")?,
      step("Q", [server_error("ERROR")?, ready()?]),
    ],
  )?
  let target = pool.Target(host: "127.0.0.1", port: 1, user: "xpg", database: "db")
  let one = pool.take({...pool.create(target, 1), idle: [backend.conn]})?
  assert pool.take(one.pool) is Err(.Exhausted {size: 1})
  let back = pool.give(one.pool, one.conn)
  assert back.idle.len() == 1 and back.out == 0
  let again = pool.take(back)?
  let dropped = pool.give(again.pool, again.conn)
  assert dropped.idle.is_empty() and dropped.out == 0
  assert pg.query(again.conn, "SELECT 1") is Err(_)
  assert pool.take(dropped) is Err(.Failed {..})
}
