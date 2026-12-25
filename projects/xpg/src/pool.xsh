##! A small pool of PostgreSQL connections for one program.
##!
##! The pool is a value: every call returns the next one. A connection that comes back is
##! reset, so the next user finds no open transaction, setting, prepared statement,
##! temporary table or lock of the one before.

use src.pg

## How to open a connection. The password stays in memory as long as the pool.
export type Target = {
  host: Str,
  port: Int,
  user: Str,
  database: Str,
  password: Str? = null,
  tls: pg.Tls? = null,
}

## The connections that nobody uses, and the number of those that are out.
export type Pool = {target: Target, size: Int, idle: List[pg.PgConn], out: Int}

## A connection and the pool without it.
export type Taken = {pool: Pool, conn: pg.PgConn}

## Why there is no connection. `Exhausted` means that all `size` connections are out.
export error PoolError = Exhausted(size: Int) | Failed(error: pg.PgError)

## A pool of at most `size` connections. None is opened yet.
export pure create(target: Target, size: Int) -> Pool {
  Pool(target:, size:, idle: [], out: 0)
}

## Takes a connection: the one returned last that still answers, or a new one. Each idle one
## costs a round trip, and one that the server has closed meanwhile is dropped.
export proc take(pool: Pool) -> Result[Taken, PoolError] {
  fail .Exhausted(size: pool.size) when pool.out >= pool.size

  var idle = pool.idle
  while ! idle.is_empty() {
    let last = idle[-1]
    idle = idle[..idle.len() - 1]
    if let Ok(alive) = pg.query(last, "") {
      return Ok(Taken(pool: {...pool, idle: idle, out: pool.out + 1}, conn: alive.conn))
    }

    let _ = last.sock.close()
  }

  let to = pool.target
  let conn = pg.connect(to.host, to.port, to.user, to.database, password: to.password, tls: to.tls) ?? { |error|
    fail .Failed(error)
  }
  Ok(Taken(pool: {...pool, idle: idle, out: pool.out + 1}, conn:))
}

## Gives a connection back, also after an error and with any record of it. One that cannot
## be reset is closed. Give each connection back once.
export proc give(pool: Pool, conn: pg.PgConn) -> Pool {
  let rest: Pool = {...pool, out: pool.out - 1}
  # The record may be older than the transaction, so the server is asked to end any.
  if let Ok(rolled) = pg.query(conn, "ROLLBACK") {
    if let Ok(clean) = pg.query(rolled.conn, "DISCARD ALL") {
      return {...rest, idle: rest.idle.push({...clean.conn, notices: [], notifications: []})}
    }
  }

  let _ = conn.sock.close()
  rest
}

## Closes the idle connections. Those that are out stay open.
export proc drain(pool: Pool) -> Pool {
  for conn in pool.idle { let _ = pg.close(conn) }

  {...pool, idle: []}
}
