##! A small report on a temporary table of a local PostgreSQL server.
##!
##! Usage: xsh examples/report.xsh PORT [ORDERS]
##! It needs a trust-authenticated server on 127.0.0.1 with the role `xpg`,
##! and leaves nothing behind. A prepared statement gives the totals of each
##! region. A portal reads the orders in steps, and the tags are counted here.

use src.pg

use src.typed

const STEP = 500

const TABLE = "CREATE TEMP TABLE orders (id int4 PRIMARY KEY, region text, amount numeric(10,2), day date, tags text[])"

const FILL = """
INSERT INTO orders
SELECT i, (ARRAY['east', 'north', 'south'])[1 + i % 3], (i * 7919 % 100003)::numeric / 100, $2::date + i % 90,
  CASE WHEN i % 10 = 0 THEN NULL WHEN i % 4 = 0 THEN ARRAY['gift', 'fast'] WHEN i % 5 = 0 THEN ARRAY['fast', NULL] ELSE '{}' END
FROM generate_series(1, $1::int4) AS i"""

const TOTALS = """
SELECT count(*) AS orders, sum(amount) AS total, min(day) AS first, max(day) AS last
FROM orders WHERE region = $1 AND day >= $2"""

pure whole(value: typed.PgValue) -> Result[Int] {
  if let .Int8(number) = value { return Ok(number) }
  fail "expected an int8"
}

proc day(value: typed.PgValue) -> Result[Str] {
  match value {
    typed.Date(.At(days)) => time.format((days + typed.EPOCH_DAYS) * 86400000000000, "%Y-%m-%d", utc: true)
    typed.SqlNull => "none"
    else => fail "expected a finite date"
  }
}

## Lines of the report. The dates start on 2026-01-01.
export proc lines(port: Int, orders: Int) -> Result[List[Str], Error] {
  var conn = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  let start = typed.Date(.At(9497))
  conn = pg.query(conn, TABLE)?.conn
  let fill = typed.prepare(conn, "fill", FILL)?
  conn = typed.execute(fill.conn, fill.statement, [.Int4(orders), start], 1)?.conn

  let totals = typed.prepare(conn, "totals", TOTALS)?.statement
  let report = collect {
    for region in ["east", "north", "south", "west"] {
      let row = typed.execute(conn, totals, [.Text(region), start], 1)?.rows[0]
      let sum = if let .Numeric(text) = row[1] { text } else { "0" }
      yield f"{region} {whole(row[0])?} orders, {sum} in total, {day(row[2])?} to {day(row[3])?}"
    }
  }

  # A portal lives inside a transaction.
  conn = pg.query(conn, "BEGIN")?.conn
  let tagged = typed.prepare(conn, "tagged", "SELECT tags FROM orders WHERE tags <> '{}' ORDER BY id")?.statement
  let portal = typed.open_portal(conn, tagged, "tags", [])?.portal
  var counts: Map[Int] = {}
  loop {
    let part = typed.fetch(conn, portal, STEP)?
    for row in part.rows {
      if let .Array(tags) = row[0] {
        for tag in tags {
          let name = if let .Text(text) = tag { text } else { "unnamed" }
          counts[name] = (counts.get(name) ?? 0) + 1
        }
      }
    }

    break unless part.suspended
  }

  conn = pg.query(conn, "COMMIT")?.conn
  let _ = pg.close(conn)?
  report + [f"{name} {counts[name]}" for name in counts.keys() |> sort]
}

proc main(...argv: List[Str]) {
  let orders = if argv.len() > 1 { argv[1] as Int } else { 5000 }
  for line in lines(argv[0] as Int, orders)? { print $line }
}
