##! Runs SQL on a PostgreSQL server and prints the rows.
##!
##! Rows are lines of tab-separated values as COPY writes them: \N for NULL, and backslash
##! escapes for tabs, line ends and backslashes. A COPY passes its data through standard
##! input or output. Notices, and the tag of each statement, go to standard error.
##!
##! The password comes from the variable PGPASSWORD. Exit codes: 1 for an error of the
##! server or connection, 2 for wrong usage.

use src.copy

use src.pg

pure cell(value: Str?) -> Str {
  if let text = value {
    text.replace("\\", with: "\\\\").replace("\t", with: "\\t").replace("\n", with: "\\n").replace("\r", with: "\\r")
  } else {
    "\\N"
  }
}

pure explain(error: pg.PgError) -> Str {
  if let .Server {severity, code, message, detail, hint, ..} = error {
    let more = if let text = detail { f"\n{text}" } else { "" }
    let advice = if let text = hint { f"\n{text}" } else { "" }
    f"{severity} {code}: {message}{more}{advice}"
  } else {
    error.message
  }
}

proc finished(conn: pg.PgConn, tag: Str) -> Result[Unit, pg.PgError] {
  for one in conn.notices { eprint f"{one.severity}: {one.message}" }

  eprint $tag
}

proc work(conn: pg.PgConn, sql: Str) -> Result[Unit, pg.PgError] {
  let words = sql.trim().upper()
  if words.starts_with("COPY") and "TO STDOUT" in words {
    var under_way = copy.open_out(conn, sql)?
    loop {
      let piece = copy.read(under_way)?
      under_way = piece.copy
      if let Err(problem) = io.write_stdout_bytes(piece.data) {
        return Err(pg.PgError.Io(f"standard output: {problem.message}"))
      }
      if let tag = piece.tag { return finished(under_way.conn, tag) }
    }
  }

  if words.starts_with("COPY") and "FROM STDIN" in words {
    let under_way = copy.open_in(conn, sql)?
    loop {
      let data = io.stdin_read(copy.PIECE) ?? {
        let _ = copy.abort(under_way, "standard input failed")
        return Err(pg.PgError.Io(f"standard input: {.message}"))
      }
      break when data.is_empty()

      copy.write(under_way, data)
    }

    let done = copy.finish(under_way)?
    return finished(done.conn, done.tag)
  }

  let done = pg.query_all(conn, sql)?
  for result in done.results {
    for row in result.rows { print ([cell(value) for value in row].join("\t")) }
  }
  finished(done.conn, [result.command_tag for result in done.results].join("\n"))
}

cli main(sql: Str, host = "127.0.0.1", port = 5432, user = "postgres", database = "postgres", ca = p"", tls = false) {
  let password = e"PGPASSWORD" ?? null
  let roots: Path? = if ca == p"" { null } else { ca }
  let secure: pg.Tls? = if tls or roots != null { pg.Tls(server_name: host, ca_certificate: roots) } else { null }
  let conn = pg.connect(host, port, user, database, password:, tls: secure) ?? { |error|
    eprint (explain(error))
    exit 1
  }
  match work(conn, sql) {
    Ok(_) => let _ = pg.close(conn)
    Err(error) => {
      eprint (explain(error))
      exit 1
    }
  }
}
