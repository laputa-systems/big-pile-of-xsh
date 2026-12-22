##! Read many rows through a portal, for comparison with pgx.
##!
##! Usage: xsh tests/read_rows.xsh PORT ROWS [digest]
##! With `digest` the rows are compared with the digest that the pgx oracle
##! left in the table xpg_reads for 10,000 and 100,000 rows. Without it they
##! are only read and counted, to measure the client alone.

use src.pg

use src.typed

use tests.typed_check

const STEP = 1000

## Digest of the rows, or the number of rows read.
export proc read(port: Int, rows: Int, digest: Bool) -> Result[Str, Error] {
  var conn = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  conn = pg.query(conn, "BEGIN")?.conn
  let sql = pg.query(conn, "SELECT sql FROM xpg_reads LIMIT 1")?.result.rows[0][0] ?? ""
  let statement = typed.prepare(conn, "many", sql)?.statement
  let portal = typed.open_portal(conn, statement, "many", [.Int4(rows)])?.portal
  var state = ""
  var count = 0
  loop {
    let part = typed.fetch(conn, portal, STEP)?
    count += part.rows.len()
    if digest {
      let lines = [[typed_check.cell(value)? for value in row].join(" ") + "\n" for row in part.rows]
      state = hash.sha256(bytes.from_text(state + lines.join(""))).hex()
    }

    break unless part.suspended
  }

  let _ = pg.close(conn)?
  if digest { state } else { f"{count}" }
}

## Compare the digest of the rows with the one from pgx.
export proc check(port: Int, rows: Int) -> Result[Unit, Error] {
  let conn = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  let stored = pg.query(conn, f"SELECT digest FROM xpg_reads WHERE rows = {rows}")?.result.rows
  let _ = pg.close(conn)?
  assert stored.len() == 1, "pgx left no digest for this number of rows"
  assert read(port, rows, true)? == stored[0][0]
  print f"{rows} rows read by portal equal pgx"
}

proc main(...argv: List[Str]) {
  let port = argv[0] as Int
  let rows = argv[1] as Int
  if argv.len() > 2 { check(port, rows) } else { print f"{read(port, rows, false)?} rows" }
}
