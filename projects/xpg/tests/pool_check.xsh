##! Checks the pool on a real server: reuse, reset, limits and connections that died.

use src.pg

use src.pool

proc one(conn: pg.PgConn, sql: Str) -> Result[Str?, pg.PgError] {
  Ok(pg.query(conn, sql)?.result.rows[0][0])
}

## Fails unless the pool behaves on the server at `port`.
export proc check(port: Int) {
  let target = pool.Target(host: "127.0.0.1", port:, user: "xpg", database: "postgres")
  let watcher = pg.connect("127.0.0.1", port, "xpg", "postgres")?
  let a = pool.take(pool.create(target, 2))?
  let b = pool.take(a.pool)?
  assert a.conn.backend_pid != b.conn.backend_pid
  assert pool.take(b.pool) is Err(.Exhausted {size: 2})

  # Everything a session can leave behind, inside a transaction that has failed.
  let _ = pg.query_all(
    a.conn,
    "SET statement_timeout = 12345; PREPARE kept AS SELECT 1; CREATE TEMP TABLE left_over (i int4); SELECT pg_advisory_lock(77); LISTEN news",
  )?
  let _ = pg.begin(a.conn)?
  assert pg.query(a.conn, "SELECT 1 / 0") is Err(.Server {..})
  let c = pool.take(pool.give(b.pool, a.conn))?
  assert c.conn.backend_pid == a.conn.backend_pid and c.conn.transaction_status == .Idle
  assert one(c.conn, "SHOW statement_timeout")? == "0"
  assert one(
    c.conn,
    "SELECT (SELECT count(*) FROM pg_prepared_statements) + (SELECT count(*) FROM pg_listening_channels()) + (SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid()) + (SELECT count(*) FROM pg_class WHERE relname = 'left_over')",
  )? == "0"

  # The server ends an idle connection, and one that is in use.
  let idle = pool.give(c.pool, c.conn)
  assert one(watcher, f"SELECT pg_terminate_backend({c.conn.backend_pid}, 5000)")? == "t"
  let d = pool.take(idle)?
  assert d.conn.backend_pid not in [a.conn.backend_pid, b.conn.backend_pid] and d.pool.idle.is_empty()
  assert one(watcher, f"SELECT pg_terminate_backend({d.conn.backend_pid}, 5000)")? == "t"
  assert pg.query(d.conn, "SELECT 1") is Err(_)
  let rest = pool.give(d.pool, d.conn)
  assert rest.idle.is_empty() and rest.out == 1

  let done = pool.drain(pool.give(rest, b.conn))
  assert done.idle.is_empty() and done.out == 0
  assert pg.query(b.conn, "SELECT 1") is Err(_)
  assert pool.take(pool.create({...target, port: 1}, 1)) is Err(.Failed {..})
  let _ = pg.close(watcher)?
  print "the pool reused, reset, replaced and closed connections"
}
