use examples.report
use src.pg
use tests.copy_check
use tests.pool_check
use tests.read_rows
use tests.typed_check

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

  let quote_value = "O'Brien \"double\" café; DROP TABLE items --"
  let quoted = pg.query_params(rows.conn, "SELECT $1::text AS value", [quote_value], 16)?
  assert quoted.suspended == false
  assert quoted.result.command_tag == "SELECT 1"
  assert quoted.result.columns[0].name == "value"
  assert quoted.result.columns[0].type_oid == 25
  assert quoted.result.rows.len() == 1
  assert quoted.result.rows[0][0] == quote_value

  let bound_nulls = pg.query_params(quoted.conn, "SELECT $1::text AS value, $2::text AS second", [null, ""], 16)?
  assert bound_nulls.result.columns.len() == 2
  assert bound_nulls.result.rows.len() == 1
  assert bound_nulls.result.rows[0][0] == null
  assert bound_nulls.result.rows[0][1] == ""

  let typed_bad = pg.query_params(bound_nulls.conn, "SELECT $1::int AS value", ["not-an-int"], 16)
  if let Err(pg.PgError.Server {code, ..}) = typed_bad {
    assert code == "22P02"
  } else {
    fail "expected typed parameter error"
  }

  let typed_ok = pg.query_params(bound_nulls.conn, "SELECT $1::int AS value", ["42"], 16)?
  assert typed_ok.result.columns[0].type_oid == 23
  assert typed_ok.result.rows.len() == 1
  assert typed_ok.result.rows[0][0] == "42"
  let typed_null = pg.query_params(typed_ok.conn, "SELECT $1::int AS value", [null], 16)?
  assert typed_null.result.columns[0].type_oid == 23
  assert typed_null.result.rows[0][0] == null

  let bounded = pg.query_params(typed_null.conn, "SELECT i FROM generate_series(1, 5) AS i ORDER BY i", [], 2)?
  assert bounded.suspended == true
  assert bounded.result.rows.len() == 2
  assert bounded.result.rows[0][0] == "1"
  assert bounded.result.columns[0].name == "i"
  let exact = pg.query_params(bounded.conn, "SELECT i FROM generate_series(1, 5) AS i ORDER BY i", [], 5)?
  assert exact.suspended and exact.result.rows.len() == 5
  assert exact.result.command_tag == ""
  let complete = pg.query_params(exact.conn, "SELECT i FROM generate_series(1, 5) AS i ORDER BY i", [], 6)?
  assert complete.suspended == false
  assert complete.result.rows.len() == 5
  assert complete.result.rows[4][0] == "5"
  assert complete.result.command_tag == "SELECT 5"
  let reused = pg.query(complete.conn, "SELECT 3")?
  assert reused.result.rows[0][0] == "3"
  let _ = pg.close(reused.conn)?
  print "PostgreSQL batch, typed columns, UTF-8, NULL, bound parameters, bounded extended query, rollback and recovery passed"
  typed_check.check(port)
  copy_check.check(port)
  pool_check.check(port)
  read_rows.check(port, 10000)
  let expected = pg.query(pg.connect("127.0.0.1", port, "xpg", "postgres")?, "SELECT line FROM xpg_report ORDER BY n")?
  assert report.lines(port, 5000)? == [row[0] ?? "" for row in expected.result.rows]
  print "examples/report.xsh equals the report that the server wrote"
}
