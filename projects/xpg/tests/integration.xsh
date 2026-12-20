##! Test harness for the xpg L1 slice.
##
## Each integration test spawns a fresh mock backend
## (`src/mock_server.xsh`) on loopback, waits for its port file,
## runs the client against it, then kills and reaps the server.
## No real PostgreSQL server is required, and no test touches a
## network beyond 127.0.0.1.
##
## The harness keeps all client code in `src/pg.xsh` and all
## server code in `src/mock_server.xsh`. Tests assert only on
## values returned through the public client API.

use src.pg

error HarnessError = Boom(message: Str)

type TestCtx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type ServerInfo = {pid: Int, port: Int, child: ProcessHandle, port_file: Path}

proc start_server(ctx: TestCtx) -> Result[ServerInfo, HarnessError] {
  let port_file = ctx.temp_root / p"port.txt"
  let mock = ctx.core_dir / p"src" / p"mock_server.xsh"
  let spawn_result = spawn run ${ctx.xsh_bin} ${mock} ${port_file}
  let child = match spawn_result {
    Ok(v) => v,
    Err(e) => {
      return Err(HarnessError.Boom(message: f"failed spawning mock server: {e.message}"))
    },
  }
  var port: Int? = null
  var waited_ms = 0
  while port == null and waited_ms < 5000 {
    let ready = process.wait_timeout([child], 50ms)
    match ready {
      Ok(v) => {
        match v {
          null => {}
          got => return Err(HarnessError.Boom(message: "mock server exited before writing its port file"))
        }
      }
      Err(_) => return Err(HarnessError.Boom(message: "failed waiting for mock server"))
    }

    if port_file.exists() {
      let text_result = port_file.read_text()
      let text = match text_result {
        Ok(v) => v,
        Err(_) => {
          return Err(HarnessError.Boom(message: "failed reading mock port file"))
        },
      }
      let parsed = text.parse_int()
      match parsed {
        Ok(v) => port = v
        Err(_) => {}
      }
    }

    let sleep_result = time.sleep(10ms)
    match sleep_result {
      Ok(_) => {}
      Err(_) => return Err(HarnessError.Boom(message: "sleep failed while waiting for mock server"))
    }

    waited_ms += 10
  }

  match port {
    null => return Err(HarnessError.Boom(message: "mock server did not write its port file"))
    value => {
      let port_value = value ?? 0
      return Ok({pid: child.pid, port: port_value, child: child, port_file: port_file})
    }
  }
}

proc stop_server(child: ProcessHandle) -> Result[Unit, HarnessError] {
  let _ = process.kill(child.pid, signal: "TERM")
  let wait_result = wait child
  match wait_result {
    Ok(v) => return Ok(())
    Err(_) => return Ok(())
  }
}

test startup_handshake_and_select_1 { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect("127.0.0.1", server.port, "xpg", "postgres")?
  assert conn.backend_pid == 424242, "backend pid"
  assert conn.backend_key == 987654321, "backend key"
  assert conn.transaction_status == "I", "idle after startup"
  let outcome = pg.query(conn, "SELECT 1")?
  assert outcome.result.command_tag == "SELECT 1", "command tag"
  assert outcome.result.columns.len() == 1, "one column"
  assert outcome.result.rows.len() == 1, "one row"
  let first = outcome.result.rows[0][0] ?? "missing"
  assert first == "1", "SELECT 1 returns text 1"
  assert outcome.conn.transaction_status == "I", "idle after query"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)?
}

test typed_text_results { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect("127.0.0.1", server.port, "xpg", "postgres")?
  let outcome = pg.query(conn, "SELECT 1, 2, 'three'")?
  assert outcome.result.rows.len() == 1, "one row"
  let row = outcome.result.rows[0]
  assert row[0] == "1", "first cell"
  assert row[1] == "2", "second cell"
  assert row[2] == "three", "third cell"
  assert outcome.result.columns[0].type_oid == 23, "int4 oid"
  assert outcome.result.columns[2].type_oid == 25, "text oid"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)?
}

test typed_float_bool_results { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect("127.0.0.1", server.port, "xpg", "postgres")?
  let outcome = pg.query(conn, "SELECT 1.5, true, 'hello'")?
  assert outcome.result.rows.len() == 1, "one row"
  let row = outcome.result.rows[0]
  let f = pg.text_to_float(row[0] ?? "0")?
  assert f == 1.5, "float8 text"
  assert pg.text_to_bool(row[1] ?? "f")? == true, "bool text"
  assert row[2] == "hello", "text cell"
  assert outcome.result.columns[0].type_oid == 701, "float8 oid"
  assert outcome.result.columns[1].type_oid == 16, "bool oid"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)?
}

test null_row { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect("127.0.0.1", server.port, "xpg", "postgres")?
  let outcome = pg.query(conn, "SELECT NULL")?
  assert outcome.result.rows.len() == 1, "one row"
  assert outcome.result.rows[0][0] == null, "NULL cell"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)?
}

test multi_row_result { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect("127.0.0.1", server.port, "xpg", "postgres")?
  let outcome = pg.query(conn, "SELECT * FROM items")?
  assert outcome.result.command_tag == "SELECT 2", "command tag"
  assert outcome.result.rows.len() == 2, "two rows"
  assert outcome.result.rows[0][0] == "1", "first id"
  assert outcome.result.rows[0][1] == "alpha", "first name"
  assert outcome.result.rows[1][0] == "2", "second id"
  assert outcome.result.rows[1][1] == "beta", "second name"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)?
}

test error_response_propagates { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect("127.0.0.1", server.port, "xpg", "postgres")?
  let result = pg.query(conn, "SELECT bad syntax")
  match result {
    Ok(_) => test.fail("expected ErrorResponse for bad syntax")
    Err(e) => {
      match e {
        pg.PgError.Server {severity, code, message} => {
          assert code == "42601", "syntax error code"
          assert severity == "ERROR", "severity"
        }
        else => test.fail("expected PgError.Server")
      }
    }
  }

  stop_server(server.child)?
}

test error_then_recover { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect("127.0.0.1", server.port, "xpg", "postgres")?
  let bad = pg.query(conn, "BAD statement")
  match bad {
    Ok(_) => test.fail("expected ErrorResponse for BAD")
    Err(_) => {}
  }

  let outcome = pg.query(conn, "SELECT 1")?
  assert outcome.result.rows[0][0] == "1", "connection usable after error"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)?
}

test auth_md5_rejected { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect("127.0.0.1", server.port, "xpg", "postgres")?
  let result = pg.query(conn, "SELECT auth_md5")
  match result {
    Ok(_) => test.fail("expected Auth error for MD5 request")
    Err(e) => {
      match e {
        pg.PgError.Auth {message} => {}
        else => test.fail("expected PgError.Auth")
      }
    }
  }

  stop_server(server.child)?
}

test connect_to_closed_port_fails { |ctx|
  let result = pg.connect("127.0.0.1", 1, "xpg", "postgres")
  match result {
    Ok(_) => test.fail("expected Io error for closed port")
    Err(e) => {
      match e {
        pg.PgError.Io {message} => {}
        else => test.fail("expected PgError.Io")
      }
    }
  }
}

test double_close_fails { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect("127.0.0.1", server.port, "xpg", "postgres")?
  let outcome = pg.query(conn, "SELECT 1")?
  let _closed = pg.close(outcome.conn)?
  let again = pg.close(_closed)
  match again {
    Ok(_) => test.fail("expected Closed error on second close")
    Err(e) => {
      match e {
        pg.PgError.Closed {message} => {}
        else => test.fail("expected PgError.Closed")
      }
    }
  }

  stop_server(server.child)?
}
