##! Logs in to a real server with SCRAM and TLS.
##!
##! Usage: xsh login_check.xsh PORT CA.pem
##! The server takes the roles `scram` and `slow` with SCRAM only, `sealed` with SCRAM over
##! TLS only, all with the password `pencil`, and has a certificate for `localhost`.

use fs
use src.pg
use time

proc told(result: Result[pg.PgConn, pg.PgError]) -> Str {
  match result {
    Ok(conn) => {
      let _ = pg.close(conn)
      "ok"
    }
    Err(.Auth {message}) => f"auth: {message}"
    Err(.Tls {message}) => f"tls: {message}"
    Err(.Server {code, ..}) => f"server: {code}"
    Err(problem) => f"other: {problem.message}"
  }
}

# The first row, with `-` for null.
proc row(conn: pg.PgConn, sql: Str) -> Result[Str, pg.PgError] {
  [value ?? "-" for value in pg.query(conn, sql)?.result.rows[0]].join(" ")
}

proc main(port_text: Str, ca_text: Str) [fs, net, env, time, error, io] {
  let port = port_text as Int
  let ca = fp"{ca_text}"
  let tls = pg.Tls(server_name: "localhost", ca_certificate: ca)
  let sealed = "SELECT ssl, version LIKE 'TLSv1.%' FROM pg_stat_ssl WHERE pid = pg_backend_pid()"

  # Without TLS.
  let plain = pg.connect("127.0.0.1", port, "scram", "postgres", password: "pencil")?
  assert row(plain, "SELECT current_user")? == "scram"
  assert row(plain, sealed)? == "f -"
  let _ = pg.close(plain)?
  assert told(pg.connect("127.0.0.1", port, "scram", "postgres", password: "pencils")) == "server: 28P01"
  assert told(pg.connect("127.0.0.1", port, "scram", "postgres")).starts_with("auth: ")
  assert told(pg.connect("127.0.0.1", port, "sealed", "postgres", password: "pencil")) == "server: 28000"

  # With TLS.
  for user in ["scram", "sealed", "xpg"] {
    let conn = pg.connect("127.0.0.1", port, user, "postgres", password: "pencil", tls:)?
    assert row(conn, "SELECT current_user")? == user
    assert row(conn, sealed)? == "t t"
    assert row(conn, "SELECT repeat('x', 3000000)")?.byte_len() == 3000000
    # The cancel takes a second connection, over TLS too.
    let stopped = pg.query(conn, "SELECT pg_sleep(30)", cancel_after: 100ms)
    if let Err(pg.PgError.Server {code, ..}) = stopped {
      assert code == "57014"
    } else {
      fail "the query must be canceled"
    }

    assert row(conn, "SELECT 1")? == "1"
    let _ = pg.close(conn)?
  }

  assert told(pg.connect("127.0.0.1", port, "scram", "postgres", password: "pencils", tls:)) == "server: 28P01"
  for wrong in [
    pg.Tls(server_name: "example.com", ca_certificate: ca),
    pg.Tls(server_name: "localhost"),
    pg.Tls(server_name: "localhost", ca_certificate: ca.parent() / p"missing.pem"),
  ] {
    assert told(pg.connect("127.0.0.1", port, "scram", "postgres", password: "pencil", tls: wrong)).starts_with("tls: ")
  }

  # `slow` was given a password with more rounds than this client does.
  assert "asks for 700000" in told(pg.connect("127.0.0.1", port, "slow", "postgres", password: "pencil"))
  print "login ok"
}
