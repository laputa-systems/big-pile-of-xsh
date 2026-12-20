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

  let batch = pg.query_all(recovered.conn, "SELECT 1 AS n; SELECT 'café' AS label, NULL, ''")?
  assert batch.results.len() == 2
  assert batch.results[0].columns[0].name == "n"
  assert batch.results[0].columns[0].type_oid == 23
  assert batch.results[0].rows[0][0] == "1"
  assert batch.results[1].columns[0].name == "label"
  assert batch.results[1].columns[0].type_oid == 25
  assert batch.results[1].rows[0][0] == "café"
  assert batch.results[1].rows[0][1] == null
  assert batch.results[1].rows[0][2] == ""
  assert batch.results[1].command_tag == "SELECT 1"

  let opened = pg.query(batch.conn, "BEGIN")?
  assert opened.conn.transaction_status == .InTransaction
  let failed = pg.query_all(opened.conn, "SELECT 1; SELECT 1 / 0; SELECT 2")
  if let Err(pg.PgError.Server {code, ..}) = failed {
    assert code == "22012"
  } else {
    fail "expected division by zero"
  }

  let rolled = pg.query(opened.conn, "ROLLBACK")?
  assert rolled.result.command_tag == "ROLLBACK"
  assert rolled.conn.transaction_status == .Idle
  let rows = pg.query(rolled.conn, "SELECT i FROM generate_series(1, 3) AS i ORDER BY i")?
  assert rows.result.command_tag == "SELECT 3"
  assert rows.result.rows.len() == 3
  assert rows.result.rows[2][0] == "3"
  let _ = pg.close(rows.conn)?
  print "PostgreSQL batch, typed columns, UTF-8, NULL, rollback and recovery passed"
}
