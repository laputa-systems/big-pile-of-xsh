##! Test harness for the xpg L1 slice.
##
## Each integration test spawns a fresh mock backend
## (`src/mock_server.xsh`) on loopback, waits for its port file,
## runs the client against it, then checks the server exit.
## No real PostgreSQL server is required, and no test touches a
## network beyond 127.0.0.1.
##
## The harness keeps all client code in `src/pg.xsh` and all
## server code in `src/mock_server.xsh`. Tests assert only on
## values returned through the public client API.

use src.pg

error HarnessError = Boom

type TestCtx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type ServerInfo = {pid: Int, port: Int, child: ProcessHandle, port_file: Path}

proc start_server(ctx: TestCtx) -> Result[ServerInfo, HarnessError] {
  let port_file = ctx.temp_root / p"port.txt"
  let mock = ctx.core_dir / p"src" / p"mock_server.xsh"
  let spawn_result = spawn run ${ctx.xsh_bin} ${mock} ${port_file}
  let child = spawn_result ?? {
    return Err(HarnessError.Boom(f"failed spawning mock server: {.message}"))
  }
  var port = null
  var waited_ms = 0
  while port == null and waited_ms < 5000 {
    let ready = process.wait_timeout([child], 50ms)
    if let Ok(v) = ready {
      match v {
        null => {}
        else => fail .Boom("mock server exited before writing its port file")
      }
    } else {
      fail .Boom("failed waiting for mock server")
    }

    if port_file.exists() {
      let text_result = port_file.read_text()
      let text = if let Ok(v) = text_result {
        v
      } else {
        fail .Boom("failed reading mock port file")
      }
      let parsed = text.parse_int()
      if let Ok(v) = parsed {
        port = v
      }
    }

    let sleep_result = time.sleep(10ms)
    match sleep_result {
      Ok(_) => {}
      Err(_) => fail .Boom("sleep failed while waiting for mock server")
    }

    waited_ms += 10
  }

  match port {
    null => Err(.Boom("mock server did not write its port file"))
    value => {
      let port_value = value ?? 0
      Ok({pid: child.pid, port: port_value, child: child, port_file: port_file})
    }
  }
}

proc stop_server(child: ProcessHandle) -> Result[Unit, HarnessError] {
  let finished = process.wait_timeout([child], 2s) ?? {
    return Err(HarnessError.Boom(f"waiting for mock: {.message}"))
  }
  if let result = finished {
    fail .Boom("mock server exited unsuccessfully") unless result.status.ok
    return Ok(())
  }

  let killed = process.kill(child.pid, signal: "KILL")
  let reaped = wait child
  fail .Boom("mock server termination failed") when killed is Err(_)
  fail .Boom("mock server did not exit after Terminate") when reaped is Err(_)
  fail .Boom("mock server exceeded shutdown timeout")
}

test startup_handshake_and_select_1 { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect(pg.LOOPBACK_HOST, server.port, "xpg", "postgres")?
  assert conn.backend_pid == 424242, "backend pid"
  assert conn.backend_key == 987654321, "backend key"
  assert conn.transaction_status == .Idle, "idle after startup"
  let outcome = pg.query(conn, "SELECT 1")?
  assert outcome.result.command_tag == "SELECT 1", "command tag"
  assert outcome.result.columns.len() == 1, "one column"
  assert outcome.result.rows.len() == 1, "one row"
  let first = outcome.result.rows[0][0] ?? "missing"
  assert first == "1", "SELECT 1 returns text 1"
  assert outcome.conn.transaction_status == .Idle, "idle after query"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)
}

test typed_text_results { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect(pg.LOOPBACK_HOST, server.port, "xpg", "postgres")?
  let outcome = pg.query(conn, "SELECT 1, 2, 'three'")?
  assert outcome.result.rows.len() == 1, "one row"
  let row = outcome.result.rows[0]
  assert row[0] == "1", "first cell"
  assert row[1] == "2", "second cell"
  assert row[2] == "three", "third cell"
  assert outcome.result.columns[0].type_oid == 23, "int4 oid"
  assert outcome.result.columns[2].type_oid == 25, "text oid"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)
}

test typed_float_bool_results { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect(pg.LOOPBACK_HOST, server.port, "xpg", "postgres")?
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
  stop_server(server.child)
}

test null_row { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect(pg.LOOPBACK_HOST, server.port, "xpg", "postgres")?
  let outcome = pg.query(conn, "SELECT NULL")?
  assert outcome.result.rows.len() == 1, "one row"
  assert outcome.result.rows[0][0] == null, "NULL cell"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)
}

test multi_row_result { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect(pg.LOOPBACK_HOST, server.port, "xpg", "postgres")?
  let outcome = pg.query(conn, "SELECT * FROM items")?
  assert outcome.result.command_tag == "SELECT 2", "command tag"
  assert outcome.result.rows.len() == 2, "two rows"
  assert outcome.result.rows[0][0] == "1", "first id"
  assert outcome.result.rows[0][1] == "alpha", "first name"
  assert outcome.result.rows[1][0] == "2", "second id"
  assert outcome.result.rows[1][1] == "beta", "second name"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)
}

test error_response_propagates { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect(pg.LOOPBACK_HOST, server.port, "xpg", "postgres")?
  let result = pg.query(conn, "SELECT bad syntax")
  match result {
    Ok(_) => test.fail("expected ErrorResponse for bad syntax")
    Err(e) => {
      if let pg.PgError.Server {severity, code, ..} = e {
        assert code == "42601", "syntax error code"
        assert severity == "ERROR", "severity"
      } else {
        test.fail("expected PgError.Server")
      }
    }
  }

  let _ = pg.close(conn)?
  stop_server(server.child)
}

test error_then_recover { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect(pg.LOOPBACK_HOST, server.port, "xpg", "postgres")?
  let bad = pg.query(conn, "BAD statement")
  match bad {
    Ok(_) => test.fail("expected ErrorResponse for BAD")
    Err(_) => {}
  }

  let outcome = pg.query(conn, "SELECT 1")?
  assert outcome.result.rows[0][0] == "1", "connection usable after error"
  let _closed = pg.close(outcome.conn)?
  stop_server(server.child)
}

test auth_md5_rejected { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect(pg.LOOPBACK_HOST, server.port, "xpg", "postgres")?
  let result = pg.query(conn, "SELECT auth_md5")
  match result {
    Ok(_) => test.fail("expected Auth error for MD5 request")
    Err(e) => {
      if let pg.PgError.Auth {..} = e {} else {
        test.fail("expected PgError.Auth")
      }
    }
  }

  stop_server(server.child)
}

test connect_to_closed_port_fails {
  let result = pg.connect(pg.LOOPBACK_HOST, 1, "xpg", "postgres")
  match result {
    Ok(_) => test.fail("expected Io error for closed port")
    Err(e) => {
      if let pg.PgError.Io {..} = e {} else {
        test.fail("expected PgError.Io")
      }
    }
  }
}

test double_close_fails { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect(pg.LOOPBACK_HOST, server.port, "xpg", "postgres")?
  let outcome = pg.query(conn, "SELECT 1")?
  let _closed = pg.close(outcome.conn)?
  let again = pg.close(_closed)
  match again {
    Ok(_) => test.fail("expected Closed error on second close")
    Err(e) => {
      if let pg.PgError.Closed {..} = e {} else {
        test.fail("expected PgError.Closed")
      }
    }
  }

  stop_server(server.child)
}

test protocol_constants_and_wire_bounds {
  assert pg.PROTOCOL_MAJOR * 65536 + pg.PROTOCOL_MINOR == 196608
  assert pg.DEFAULT_PORT == 5432
  assert [pg.OID_BOOL, pg.OID_INT8, pg.OID_INT4, pg.OID_TEXT] == [16, 20, 23, 25]
  assert [pg.OID_FLOAT4, pg.OID_FLOAT8] == [700, 701]
  assert pg.i16_bytes(258)?.hex() == "0102"
  assert pg.i16_bytes(65536) is Err(_)
  assert pg.text_to_int("-42")? == -42
  assert pg.text_to_int("42x") is Err(_)
}

test startup_parameters_are_terminated {
  assert pg.startup_message("xpg", "postgres")?.hex() == "0000002400030000757365720078706700646174616261736500706f7374677265730000"
}

test separate_simple_query_results { |ctx|
  let server = start_server(ctx)?
  let conn = pg.connect(pg.LOOPBACK_HOST, server.port, "xpg", "postgres")?
  let sql = "SELECT 1; SELECT NULL"
  let batch = pg.query_all(conn, sql)?
  assert batch.results.len() == 2
  assert batch.results[0].rows.len() == 1
  assert batch.results[0].rows[0][0] == "1"
  assert batch.results[0].columns[0].type_oid == 23
  assert batch.results[1].rows.len() == 1
  assert batch.results[1].rows[0][0] == null
  assert batch.results[1].columns[0].type_oid == 25
  assert pg.query(batch.conn, sql) is Err(pg.PgError.Protocol {..})
  let empty = pg.query_all(batch.conn, "")?
  assert empty.results.is_empty()
  let next = pg.query(empty.conn, "SELECT 1")?
  assert next.result.rows[0][0] == "1"
  let _ = pg.close(next.conn)?
  stop_server(server.child)
}
