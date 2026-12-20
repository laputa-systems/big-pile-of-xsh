##! Integration tests: XSH client against the XSH broker on loopback.
##
## Each test starts a fresh broker subprocess with `process.spawn_duplex`,
## reads its `READY <port>` line, drives it with the XSH client, and cancels
## the broker on exit. No external services.
use client
use frame

## Starts the broker subprocess; returns the handle and bound port.
type BrokerHandle = {handle: ProcessHandle, port: Int}

proc start_broker(root: Path) [fs, net, process, error] -> Result[BrokerHandle, Error] {
  let xsh = process.which("xsh")?
  let server = root / p"src/server.xsh"
  let cmd = process.command_argv(xsh, [xsh, server, "serve", "127.0.0.1", "0"])
  let handle = process.spawn_duplex(cmd, lifetime: 60 * 1s)?
  let line = handle.read_stdout_line(256, timeout: 5 * 1s)?
  if line == null { fail "broker did not print READY" }
  let text = line as Str
  let port = text.split(" ")[1].parse_int_decimal()?
  Ok({handle: handle, port: port})
}

test handshake_and_ping { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let c0 = client.connect("127.0.0.1", srv.port)?
  let c1 = client.ping(c0)?
  let _ = client.close(c1)?
  let _ = srv.handle.cancel()
}

test pub_sub_delivery { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let sub0 = client.connect("127.0.0.1", srv.port)?
  let sub = client.subscribe(sub0, "foo", null)
  let pub0 = client.connect("127.0.0.1", srv.port)?
  let _ = client.publish(pub0, "foo", null, bytes.from_text("hello"))?
  let got = client.next_msg(sub.client)?
  assert got.frame.tokens[1] == "foo"
  assert got.frame.payload as Str == "hello"
  let _ = client.close(got.client)?
  let _ = client.close(pub0)?
  let _ = srv.handle.cancel()
}

test request_reply { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let responder0 = client.connect("127.0.0.1", srv.port)?
  let resp_sub = client.subscribe(responder0, "help", null)
  let requester0 = client.connect("127.0.0.1", srv.port)?
  let inbox = "_INBOX.1"
  let sub = client.subscribe(requester0, inbox, null)
  let _ = client.publish(sub.client, "help", inbox, bytes.from_text("ping"))?
  let req = client.next_msg(resp_sub.client)?
  assert req.frame.tokens[1] == "help"
  assert req.frame.payload as Str == "ping"
  assert req.frame.tokens[3] == inbox
  let _ = client.publish(req.client, inbox, null, bytes.from_text("pong"))?
  let reply = client.next_msg(sub.client)?
  assert reply.frame.payload as Str == "pong"
  let _ = client.close(reply.client)?
  let _ = client.close(req.client)?
  let _ = srv.handle.cancel()
}

test wildcard_delivery { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let sub0 = client.connect("127.0.0.1", srv.port)?
  let sub = client.subscribe(sub0, "bar.*", null)
  let pub0 = client.connect("127.0.0.1", srv.port)?
  let _ = client.publish(pub0, "bar.baz", null, bytes.from_text("wild"))?
  let got = client.next_msg(sub.client)?
  assert got.frame.tokens[1] == "bar.baz"
  assert got.frame.payload as Str == "wild"
  let _ = client.close(got.client)?
  let _ = client.close(pub0)?
  let _ = srv.handle.cancel()
}

test binary_payload { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let sub0 = client.connect("127.0.0.1", srv.port)?
  let sub = client.subscribe(sub0, "bin", null)
  let pub0 = client.connect("127.0.0.1", srv.port)?
  let _ = client.publish(pub0, "bin", null, b"\0\xff\0\xfe")?
  let got = client.next_msg(sub.client)?
  assert got.frame.payload == b"\0\xff\0\xfe"
  let _ = client.close(got.client)?
  let _ = client.close(pub0)?
  let _ = srv.handle.cancel()
}

test malformed_input_closes_connection { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let conn = net.connect("127.0.0.1", srv.port, timeout: 3 * 1s)?
  let _ = conn.recv(65536, timeout: 3 * 1s)?
  let _ = conn.send(bytes.from_text("CONNECT {\"verbose\":false}\r\n"), timeout: 3 * 1s)?
  let _ = conn.send(bytes.from_text("PUB foo xx\r\nhello\r\n"), timeout: 3 * 1s)?
  if let Ok(data) = conn.recv(65536, timeout: 3 * 1s) {
    assert data.is_empty()
  }

  let _ = conn.close()
  let _ = srv.handle.cancel()
}

test request_subscribes_before_publish { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let c = client.connect("127.0.0.1", srv.port)?
  let reply = client.request(c, "_INBOX.1", b"hello")?
  assert reply.frame.payload == b"hello"
  assert reply.client.inbox_n == 2
  let _ = client.close(reply.client)?
  let _ = srv.handle.cancel()
}

test queue_subscription_preserves_sid { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let c = client.connect("127.0.0.1", srv.port)?
  let _ = c.conn.send(b"SUB jobs workers 42\r\n", timeout: 3 * 1s)?
  let ready = client.ping(c)?
  let publisher = client.connect("127.0.0.1", srv.port)?
  let _ = client.publish(publisher, "jobs", null, b"work")?
  let got = client.next_msg(ready)?
  assert got.frame.tokens[2] == "42"
  assert got.frame.payload == b"work"
  let _ = client.close(got.client)?
  let _ = client.close(publisher)?
  let _ = srv.handle.cancel()
}

test queue_group_delivers_once { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let a = client.connect("127.0.0.1", srv.port)?
  let a_sub = client.subscribe(a, "jobs", "workers")
  let a_ready = client.ping(a_sub.client)?
  let b = client.connect("127.0.0.1", srv.port)?
  let b_sub = client.subscribe(b, "jobs", "workers")
  let b_ready = client.ping(b_sub.client)?
  let publisher = client.connect("127.0.0.1", srv.port)?
  let _ = client.publish(publisher, "jobs", null, b"work")?
  let got = client.next_msg(a_ready)?
  assert got.frame.payload == b"work"
  match b_ready.conn.recv(1024, timeout: 100 * 1ms) {
    Ok(_) => test.fail("second queue member received data")
    Err(_) => {}
  }

  let _ = client.close(got.client)?
  let _ = client.close(b_ready)?
  let _ = client.close(publisher)?
  let _ = srv.handle.cancel()
}
