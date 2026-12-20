##! Integration tests: XSH client against the XSH broker on loopback.
##
## Each test starts a fresh broker subprocess with `process.spawn_duplex`,
## reads its `READY <port>` line, drives it with the XSH client, and cancels
## the broker on exit. No external services.
use client as client
use frame as frame

## Starts the broker subprocess; returns the handle and bound port.
type BrokerHandle = {handle: ProcessHandle, port: Int}

proc start_broker() [fs, net, process, error] -> Result[BrokerHandle, Error] {
  let xsh = process.which("xsh")?
  let server = fs.cwd()? / p"src/server.xsh"
  let cmd = process.command_argv(xsh.display(), [xsh.display(), server.display(), "serve", "127.0.0.1", "0"])
  let handle = process.spawn_duplex(cmd, lifetime: time.seconds(60))?
  let line = handle.read_stdout_line(256, timeout: time.seconds(5))?
  if line == null { fail "broker did not print READY" }
  let text = line.utf8()?
  let port = text.split(" ")[1].parse_int_decimal()?
  Ok({handle: handle, port: port})
}

test handshake_and_ping {
  let srv = start_broker()?
  let c0 = client.connect("127.0.0.1", srv.port)?
  let c1 = client.ping(c0)?
  let _ = client.close(c1)?
  let _ = srv.handle.cancel()
}

test pub_sub_delivery {
  let srv = start_broker()?
  let sub0 = client.connect("127.0.0.1", srv.port)?
  let sub = client.subscribe(sub0, "foo", null)
  let pub0 = client.connect("127.0.0.1", srv.port)?
  let _ = client.publish(pub0, "foo", null, bytes.from_text("hello"))?
  let got = client.next_msg(sub.client)?
  assert got.frame.tokens[1] == "foo"
  assert got.frame.payload.utf8()? == "hello"
  let _ = client.close(got.client)?
  let _ = client.close(pub0)?
  let _ = srv.handle.cancel()
}

test request_reply {
  let srv = start_broker()?
  let responder0 = client.connect("127.0.0.1", srv.port)?
  let resp_sub = client.subscribe(responder0, "help", null)
  let requester0 = client.connect("127.0.0.1", srv.port)?
  let inbox = "_INBOX.1"
  let sub = client.subscribe(requester0, inbox, null)
  let _ = client.publish(sub.client, "help", inbox, bytes.from_text("ping"))?
  let req = client.next_msg(resp_sub.client)?
  assert req.frame.tokens[1] == "help"
  assert req.frame.payload.utf8()? == "ping"
  assert req.frame.tokens[3] == inbox
  let _ = client.publish(req.client, inbox, null, bytes.from_text("pong"))?
  let reply = client.next_msg(sub.client)?
  assert reply.frame.payload.utf8()? == "pong"
  let _ = client.close(reply.client)?
  let _ = client.close(req.client)?
  let _ = srv.handle.cancel()
}

test wildcard_delivery {
  let srv = start_broker()?
  let sub0 = client.connect("127.0.0.1", srv.port)?
  let sub = client.subscribe(sub0, "bar.*", null)
  let pub0 = client.connect("127.0.0.1", srv.port)?
  let _ = client.publish(pub0, "bar.baz", null, bytes.from_text("wild"))?
  let got = client.next_msg(sub.client)?
  assert got.frame.tokens[1] == "bar.baz"
  assert got.frame.payload.utf8()? == "wild"
  let _ = client.close(got.client)?
  let _ = client.close(pub0)?
  let _ = srv.handle.cancel()
}

test binary_payload {
  let srv = start_broker()?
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

test malformed_input_closes_connection {
  let srv = start_broker()?
  let conn = net.connect("127.0.0.1", srv.port, timeout: time.seconds(3))?
  let _ = conn.recv(65536, timeout: time.seconds(3))?
  let _ = conn.send(bytes.from_text("CONNECT {\"verbose\":false}\r\n"), timeout: time.seconds(3))?
  let _ = conn.send(bytes.from_text("PUB foo xx\r\nhello\r\n"), timeout: time.seconds(3))?
  match conn.recv(65536, timeout: time.seconds(3)) {
    Ok(data) => assert data.is_empty()
    Err(_) => {}
  }

  let _ = conn.close()
  let _ = srv.handle.cancel()
}
