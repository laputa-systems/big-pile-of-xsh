use src.pg

proc main(...argv: List[Str]) {
  let port = argv[0] as Int
  let conn = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  let first = pg.query(conn, "SELECT 1, NULL")?
  assert first.result.rows.len() == 1
  assert first.result.rows[0][0] == "1"
  assert first.result.rows[0][1] == null
  assert first.result.command_tag == "SELECT 1"

  let bad = pg.query(first.conn, "SELECT FROM WHERE")
  if let Err(pg.PgError.Server {code, ..}) = bad {
    assert code == "42601"
  } else {
    fail "expected syntax error"
  }

  let recovered = pg.query(first.conn, "SELECT 2")?
  assert recovered.result.rows.len() == 1
  assert recovered.result.rows[0][0] == "2"

  let _ = pg.close(recovered.conn)?
  print "PostgreSQL simple query, NULL and error recovery passed"
}
