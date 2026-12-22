##! Integration tests: XSH client against the XSH broker on loopback.
##
## Each test starts a fresh broker subprocess with `process.spawn_duplex`,
## reads its `READY <port>` line, drives it with the XSH client, and cancels
## the broker on exit. No external services.
use client
use frame

## Starts the broker subprocess; returns the handle and bound port.
type BrokerHandle = {handle: ProcessHandle, port: Int}

proc start_broker(root: Path) -> Result[BrokerHandle, Error] {
  start_broker_with(root, [])
}

proc start_broker_with(root: Path, options: List[Str]) [fs, net, process, error] -> Result[BrokerHandle, Error] {
  let xsh = process.which("xsh")?
  let server = root / p"src/server.xsh"
  let cmd = process.command_argv(xsh, [f"{xsh}", f"{server}", "serve", "127.0.0.1", "0", @options])
  let handle = process.spawn_duplex(cmd, lifetime: 60 * 1s)?
  let line = handle.read_stdout_line(256, timeout: 5 * 1s)?
  if line == null { fail "broker did not print READY" }
  let text = line as Str
  let port = text.split(" ")[1].parse_int_decimal()?
  Ok({handle: handle, port: port})
}

type Subscriber = {client: client.Client, sid: Int}

## Connects, subscribes and flushes with PING so the SUB is registered.
proc connect_sub(port: Int, subject: Str, queue: Str?) -> Result[Subscriber, Error] {
  let c = client.connect("127.0.0.1", port)?
  let sub = client.subscribe(c, subject, queue)
  let ready = client.ping(sub.client)?
  Ok({client: ready, sid: sub.sid})
}

## Publishes m0..m(count-1) on one subject and returns the updated client.
proc publish_many(c: client.Client, subject: Str, count: Int) -> Result[client.Client, Error] {
  var cur = c
  var i = 0
  while i < count {
    cur = client.publish(cur, subject, null, bytes.from_text(f"m{i}"))?
    i = i + 1
  }

  Ok(cur)
}

type ReadMessages = {client: client.Client, payloads: List[Bytes]}

## Reads exactly `count` MSG payloads in arrival order.
proc read_messages(c: client.Client, count: Int) -> Result[ReadMessages, Error] {
  var cur = c
  var i = 0
  let payloads: List[Bytes] = collect {
    while i < count {
      let got = client.next_msg(cur)?
      cur = got.client
      yield got.frame.payload
      i = i + 1
    }
  }
  Ok({client: cur, payloads: payloads})
}

## Sends UNSUB (optionally with max_msgs) and flushes with PING.
proc send_unsub(c: client.Client, sid: Int, max_msgs: Int?) -> Result[client.Client, Error] {
  let line = if max_msgs == null {
    bytes.from_text(f"UNSUB {sid}\r\n")
  } else {
    let limit = max_msgs
    bytes.from_text(f"UNSUB {sid} {limit}\r\n")
  }
  let _ = c.conn.send(line, timeout: 3 * 1s)?
  client.ping(c)
}

## Fails if the connection has buffered or in-flight bytes beyond expectations.
proc expect_quiet(c: client.Client) -> Result[Unit, Error] {
  guard c.buf.is_empty() else { fail "unexpected buffered data" }
  match c.conn.recv(1024, timeout: 100 * 1ms) {
    Ok(_) => fail "unexpected message"
    Err(_) => Ok(())
  }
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

test queue_group_rotates_fairly { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let a = connect_sub(srv.port, "jobs", "workers")?
  let b = connect_sub(srv.port, "jobs", "workers")?
  let c = connect_sub(srv.port, "jobs", "workers")?
  let publisher = client.connect("127.0.0.1", srv.port)?
  let pub = publish_many(publisher, "jobs", 6)?
  let a_got = read_messages(a.client, 2)?
  assert a_got.payloads == [b"m0", b"m3"]
  let b_got = read_messages(b.client, 2)?
  assert b_got.payloads == [b"m1", b"m4"]
  let c_got = read_messages(c.client, 2)?
  assert c_got.payloads == [b"m2", b"m5"]
  let _ = expect_quiet(a_got.client)?
  let _ = expect_quiet(b_got.client)?
  let _ = expect_quiet(c_got.client)?
  let _ = client.close(a_got.client)?
  let _ = client.close(b_got.client)?
  let _ = client.close(c_got.client)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}

test queue_groups_fanout_to_competing_subscribers { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let a1 = connect_sub(srv.port, "jobs", "alpha")?
  let a2 = connect_sub(srv.port, "jobs", "alpha")?
  let b1 = connect_sub(srv.port, "jobs", "beta")?
  let b2 = connect_sub(srv.port, "jobs", "beta")?
  let plain = connect_sub(srv.port, "jobs", null)?
  let wild = connect_sub(srv.port, ">", null)?
  let publisher = client.connect("127.0.0.1", srv.port)?
  let pub = publish_many(publisher, "jobs", 4)?
  let a1_got = read_messages(a1.client, 2)?
  assert a1_got.payloads == [b"m0", b"m2"]
  let a2_got = read_messages(a2.client, 2)?
  assert a2_got.payloads == [b"m1", b"m3"]
  let b1_got = read_messages(b1.client, 2)?
  assert b1_got.payloads == [b"m0", b"m2"]
  let b2_got = read_messages(b2.client, 2)?
  assert b2_got.payloads == [b"m1", b"m3"]
  let plain_got = read_messages(plain.client, 4)?
  assert plain_got.payloads == [b"m0", b"m1", b"m2", b"m3"]
  let wild_got = read_messages(wild.client, 4)?
  assert wild_got.payloads == [b"m0", b"m1", b"m2", b"m3"]
  let _ = expect_quiet(a1_got.client)?
  let _ = expect_quiet(a2_got.client)?
  let _ = expect_quiet(b1_got.client)?
  let _ = expect_quiet(b2_got.client)?
  let _ = expect_quiet(plain_got.client)?
  let _ = expect_quiet(wild_got.client)?
  let _ = client.close(a1_got.client)?
  let _ = client.close(a2_got.client)?
  let _ = client.close(b1_got.client)?
  let _ = client.close(b2_got.client)?
  let _ = client.close(plain_got.client)?
  let _ = client.close(wild_got.client)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}

test queue_group_unsub_removes_member { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let a = connect_sub(srv.port, "jobs", "workers")?
  let b = connect_sub(srv.port, "jobs", "workers")?
  let c = connect_sub(srv.port, "jobs", "workers")?
  let publisher = client.connect("127.0.0.1", srv.port)?
  var pub = client.publish(publisher, "jobs", null, b"m0")?
  let a0 = read_messages(a.client, 1)?
  assert a0.payloads == [b"m0"]
  let _ = b.client.conn.send(bytes.from_text(f"UNSUB {b.sid}\r\n"), timeout: 3 * 1s)?
  let b_after = client.ping(b.client)?
  var i = 1
  while i < 5 {
    pub = client.publish(pub, "jobs", null, bytes.from_text(f"m{i}"))?
    i = i + 1
  }

  let a_rest = read_messages(a0.client, 2)?
  assert a_rest.payloads == [b"m2", b"m4"]
  let c_got = read_messages(c.client, 2)?
  assert c_got.payloads == [b"m1", b"m3"]
  let _ = expect_quiet(a_rest.client)?
  let _ = expect_quiet(c_got.client)?
  let _ = expect_quiet(b_after)?
  let _ = client.close(a_rest.client)?
  let _ = client.close(c_got.client)?
  let _ = client.close(b_after)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}

test queue_group_disconnect_removes_member { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let a = connect_sub(srv.port, "jobs", "workers")?
  let b = connect_sub(srv.port, "jobs", "workers")?
  let c = connect_sub(srv.port, "jobs", "workers")?
  let publisher = client.connect("127.0.0.1", srv.port)?
  let _ = client.close(b.client)?
  let _ = time.sleep(50 * 1ms)
  let pub = publish_many(publisher, "jobs", 4)?
  let a_got = read_messages(a.client, 2)?
  assert a_got.payloads == [b"m0", b"m2"]
  let c_got = read_messages(c.client, 2)?
  assert c_got.payloads == [b"m1", b"m3"]
  let _ = expect_quiet(a_got.client)?
  let _ = expect_quiet(c_got.client)?
  let _ = client.close(a_got.client)?
  let _ = client.close(c_got.client)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}

test plain_unsub_removes_subscriber { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let a = connect_sub(srv.port, "jobs", null)?
  let b = connect_sub(srv.port, "jobs", null)?
  let publisher = client.connect("127.0.0.1", srv.port)?
  let _ = a.client.conn.send(bytes.from_text(f"UNSUB {a.sid}\r\n"), timeout: 3 * 1s)?
  let a_after = client.ping(a.client)?
  let pub = publish_many(publisher, "jobs", 2)?
  let b_got = read_messages(b.client, 2)?
  assert b_got.payloads == [b"m0", b"m1"]
  let _ = expect_quiet(a_after)?
  let _ = expect_quiet(b_got.client)?
  let _ = client.close(a_after)?
  let _ = client.close(b_got.client)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}

test unsub_max_msgs_is_absolute { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let sub = connect_sub(srv.port, "limit", null)?
  let publisher = client.connect("127.0.0.1", srv.port)?
  var pub = client.publish(publisher, "limit", null, b"m0")?
  let first = read_messages(sub.client, 1)?
  assert first.payloads == [b"m0"]
  let sub_ready = send_unsub(first.client, sub.sid, 3)?
  var i = 1
  while i < 5 {
    pub = client.publish(pub, "limit", null, bytes.from_text(f"m{i}"))?
    i = i + 1
  }

  let rest = read_messages(sub_ready, 2)?
  assert rest.payloads == [b"m1", b"m2"]
  let _ = expect_quiet(rest.client)?
  let _ = client.close(rest.client)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}

test unsub_max_msgs_repeated_requests { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let sub = connect_sub(srv.port, "repeat", null)?
  let publisher = client.connect("127.0.0.1", srv.port)?
  var pub = client.publish(publisher, "repeat", null, b"m0")?
  let first = read_messages(sub.client, 1)?
  assert first.payloads == [b"m0"]
  let limited = send_unsub(first.client, sub.sid, 5)?
  let replaced = send_unsub(limited, sub.sid, 3)?
  var i = 1
  while i < 4 {
    pub = client.publish(pub, "repeat", null, bytes.from_text(f"m{i}"))?
    i = i + 1
  }

  let rest = read_messages(replaced, 2)?
  assert rest.payloads == [b"m1", b"m2"]
  let after = send_unsub(rest.client, sub.sid, 4)?
  let _ = client.publish(after, "repeat", null, b"m4")?
  let _ = expect_quiet(after)?
  let _ = client.close(after)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}

test unsub_max_msgs_at_delivered_removes_immediately { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let sub = connect_sub(srv.port, "equal", null)?
  let publisher = client.connect("127.0.0.1", srv.port)?
  let pub = publish_many(publisher, "equal", 2)?
  let got = read_messages(sub.client, 2)?
  assert got.payloads == [b"m0", b"m1"]
  let ready = send_unsub(got.client, sub.sid, 2)?
  let _ = publish_many(pub, "equal", 2)?
  let _ = expect_quiet(ready)?

  let zero = connect_sub(srv.port, "zero", null)?
  let zero_ready = send_unsub(zero.client, zero.sid, 0)?
  let _ = publish_many(pub, "zero", 2)?
  let _ = expect_quiet(zero_ready)?
  let _ = client.close(ready)?
  let _ = client.close(zero_ready)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}

test unsub_max_msgs_queue_member_cleanup { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let a = connect_sub(srv.port, "jobs", "workers")?
  let b = connect_sub(srv.port, "jobs", "workers")?
  let publisher = client.connect("127.0.0.1", srv.port)?
  var pub = client.publish(publisher, "jobs", null, b"m0")?
  let a0 = read_messages(a.client, 1)?
  assert a0.payloads == [b"m0"]
  let a_ready = send_unsub(a0.client, a.sid, 2)?
  var i = 1
  while i < 5 {
    pub = client.publish(pub, "jobs", null, bytes.from_text(f"m{i}"))?
    i = i + 1
  }

  let a_rest = read_messages(a_ready, 1)?
  assert a_rest.payloads == [b"m2"]
  let b_rest = read_messages(b.client, 3)?
  assert b_rest.payloads == [b"m1", b"m3", b"m4"]
  let _ = expect_quiet(a_rest.client)?
  let _ = expect_quiet(b_rest.client)?
  let _ = client.close(a_rest.client)?
  let _ = client.close(b_rest.client)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}

test clear_partial_frame_after_delivery { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let sub = connect_sub(srv.port, "large", null)?
  let publisher = client.connect("127.0.0.1", srv.port)?
  let payload = b"z".repeat(131072)?
  let sent = client.publish(publisher, "large", null, payload)?
  let first = client.next_msg(sub.client)?
  assert first.frame.payload == payload
  let again = client.publish(sent, "large", null, b"next")?
  let second = client.next_msg(first.client)?
  assert second.frame.payload == b"next"
  let _ = client.close(again)?
  let _ = client.close(second.client)?
  let _ = srv.handle.cancel()
}

test message_limit_drops_only_the_peer_that_stops_reading { |ctx|
  let srv = start_broker_with(ctx.core_dir, ["--max-pending-messages=2"])?
  let stalled = connect_sub(srv.port, "large", null)?
  let healthy = connect_sub(srv.port, "large", null)?
  var pub = client.connect("127.0.0.1", srv.port)?
  var reader = healthy.client
  let filler = b"z".repeat(1048570)?
  # More than the socket buffers hold, so that messages have to queue.
  for i in range(24) {
    let payload = bytes.concat([bytes.pack_le(i, 4)?, filler])
    pub = client.publish(pub, "large", null, payload)?
    let got = client.next_msg(reader)?
    assert got.frame.payload == payload
    reader = got.client
  }

  # The dropped peer still reads what the host had accepted: whole messages in
  # order, then a cut one.
  var cur = stalled.client
  var count = 0
  var open = true
  while open {
    if let Ok(got) = client.next_msg(cur) {
      assert got.frame.payload[..4] == bytes.pack_le(count, 4)?
      count += 1
      cur = got.client
    } else {
      open = false
    }
  }

  assert count < 22
  let _ = client.close(cur)?
  let _ = client.close(reader)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}

test limits_out_of_range_are_refused { |ctx|
  let xsh = process.which("xsh")?
  let server = ctx.core_dir / p"src/server.xsh"
  for option in [
    "--max-pending=1048575",
    "--max-pending-messages=0",
    "--write-deadline-ms=0",
    "--write-deadline-ms=3600001",
  ] {
    let cmd = process.command_argv(xsh, [xsh, server, "serve", "127.0.0.1", "0", option])
    let broker = process.spawn_duplex(cmd, lifetime: 10 * 1s)?
    assert broker.read_stdout_line(256, timeout: 5 * 1s)? == null, option
    let _ = broker.cancel()
  }
}

pure shown(data: Bytes) -> Str {
  data[..300].utf8() ?? data[..300].hex()
}

type Reply = {data: Bytes, closed: Bool}

## Sends raw bytes on a new connection and reads what comes back until the
## broker closes, or until `length` bytes have come and no more follow.
proc exchange(port: Int, sent: Bytes, length: Int) -> Result[Reply, Error] {
  let conn = net.connect("127.0.0.1", port, timeout: 3 * 1s)?
  var data = b""
  while data.find(b"\r\n") == null {
    data = bytes.concat([data, conn.recv(65536, timeout: 3 * 1s)?])
  }

  data = b""
  let _ = conn.send(sent, timeout: 3 * 1s)?
  var closed = false
  loop {
    let patience = if data.len() < length { 3000 } else { 60 }
    match conn.recv(65536, timeout: time.millis(patience)) {
      Ok(more) => {
        if more.is_empty() {
          closed = true
          break
        }

        data = bytes.concat([data, more])
      }
      Err(.Timeout) => break
      else => {
        closed = true
        break
      }
    }
  }

  let _ = conn.close()
  Ok({data: data, closed: closed})
}

test bad_input_closes_only_its_own_connection { |ctx|
  let srv = start_broker(ctx.core_dir)?
  var other = connect_sub(srv.port, "still.here", null)?.client
  for line in [
    b"CONNECT",
    b"CONNECT ",
    b"CONNECT []",
    b"CONNECT 5",
    b"CONNECT \"x\"",
    b"CONNECT {",
    b"CONNECT {} x",
    b"CONNECT {\"verbose\":1}",
    b"CONNECT {\"name\":5}",
    b"CONNECT {\"protocol\":1.5}",
    b"CONNECT {\"protocol\":2}",
    b"CONNECT {\"account\":\"x\"}",
    b"CONNECT {\"new_account\":true}",
    b"CONNECT {\"no_responders\":true}",
    b"CONNECT {\"import\":5}",
    bytes.concat([b"CONNECT ", b"[".repeat(60000)?]),
    b"",
    b" ",
    b"\t",
    b"SUB",
    b"SUB a",
    b"SUB a b c 1",
    b"UNSUB",
    b"UNSUB 1 2 3",
    b"PUB",
    b"PUB 1",
    b"PUB a",
    b"PUB a -1",
    b"PUB a +1",
    b"PUB a 0000000001",
    b"PUB a 99999999999999999999",
    b"PUB a 1048577",
    b"PUB a r s t 1",
    b"MSG",
    b"MSG a 1 1\r\nx",
    b"HPUB",
    b"HMSG a 1 1\r\nx",
    b"HPUB a 1 1\r\nx",
    b"CONNECT {\"headers\":true}\r\nHPUB a 2 1\r\nx",
    b"CONNECT {\"headers\":true}\r\nHPUB a x 1\r\nx",
    b"CONNECT {\"headers\":true}\r\nHPUB a 1\r\nx",
    b"CONNECT {\"headers\":true}\r\nHPUB a 1048577 1048577",
    b"INFO [",
    b"PING a\rb",
    b"PUB a 1\r\nxy\r\n",
    bytes.concat([b"SUB ", b"a".repeat(4095)?, b" 2"]),
    b"QUIT",
    b"BOGUS",
    b"\xff\xfe",
    b"\0",
    b"A".repeat(65600)?,
  ] {
    # The PUB would come back if the broker went on after the bad line.
    let sent = bytes.concat([b"SUB a 1\r\n", line, b"\r\nPUB a 1\r\nz\r\nPING\r\n"])
    let got = exchange(srv.port, sent, 65536)?
    assert got.closed, shown(line)
    assert got.data.find(b"MSG") == null and got.data.find(b"PONG") == null, shown(line)
    other = client.ping(other)?
  }

  let _ = client.close(other)?
  let _ = srv.handle.cancel()
}

# The expected bytes are what the pinned nats-server sends for the same input.
# `TestSameBytes` in oracle/protocol_test.go compares these and more.
test options_and_subjects_answer_as_nats_server_does { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let echo = b"SUB a 1\r\nPUB a 1\r\nx\r\nPING\r\n"
  let cases = [
    {
      sent: echo,
      want: b"+OK\r\n+OK\r\nMSG a 1 1\r\nx\r\nPONG\r\n",
    },
    {
      sent: bytes.concat([b"CONNECT {\"verbose\": false, \"name\": \"a b c d e f g h i j\"}\r\n", echo]),
      want: b"MSG a 1 1\r\nx\r\nPONG\r\n",
    },
    {
      sent: bytes.concat([b"CONNECT {\"verbose\":true}\r\n", echo]),
      want: b"+OK\r\n+OK\r\n+OK\r\nMSG a 1 1\r\nx\r\nPONG\r\n",
    },
    {
      sent: bytes.concat([b"CONNECT null\r\n", echo]),
      want: b"+OK\r\n+OK\r\n+OK\r\nMSG a 1 1\r\nx\r\nPONG\r\n",
    },
    {
      sent: bytes.concat([b"CONNECT {\"verbose\":false,\"echo\":false}\r\n", echo]),
      want: b"PONG\r\n",
    },
    {
      sent: b"connect {\"VERBOSE\":false}\r\nsub a 1\r\nPub\ta\t001\r\nx\r\nPONG\r\nping\r\n",
      want: b"MSG a 1 001\r\nx\r\nPONG\r\n",
    },
    {
      sent: b"CONNECT {\"verbose\":false}\r\nSUB a 1\r\nCONNECT {\"echo\":false}\r\nPUB a 1\r\nx\r\nSUB a 1\r\nPUB a 1\r\nx\r\nPING\r\n",
      want: b"PONG\r\n",
    },
    {
      sent: b"CONNECT {\"verbose\":false}\r\nSUB a..b 1\r\nSUB >.a 1\r\nSUB . 1\r\nSUB a.>b 1\r\nSUB > 2\r\nPUB a..b 1\r\nx\r\nPUB a.* 1\r\ny\r\nPING\r\n",
      want: b"-ERR 'Invalid Subject'\r\n-ERR 'Invalid Subject'\r\n-ERR 'Invalid Subject'\r\n-ERR 'Invalid Publish Subject'\r\n-ERR 'Invalid Publish Subject'\r\nMSG a.* 2 1\r\ny\r\nPONG\r\n",
    },
    {
      sent: b"CONNECT {\"verbose\":false,\"pedantic\":false}\r\nSUB > 1\r\nPUB a..b 1\r\nx\r\nPUB a.* 1\r\ny\r\nPING\r\n",
      want: b"MSG a.* 1 1\r\ny\r\nPONG\r\n",
    },
    {
      sent: b"CONNECT {\"verbose\":false}\nSUB a x7\nSUB b 007\r\n+OK\r\nINFO {}\r\nPUB a 1\nx\r\nUNSUB 7\r\nPUB b 1\r\ny\r\nPINGX\r\n",
      want: b"MSG a x7 1\r\nx\r\nMSG b 007 1\r\ny\r\nPONG\r\n",
    },
    {
      sent: b"CONNECT {\"verbose\":false,\"headers\":true}\r\nSUB a 1\r\nHPUB a r 24 25\r\nNATS/1.0\r\nKey: value\r\n\r\nx\r\nHPUB a 0 1\r\ny\r\nPING\r\n",
      want: b"HMSG a 1 r 24 25\r\nNATS/1.0\r\nKey: value\r\n\r\nx\r\nMSG a 1 1\r\ny\r\nPONG\r\n",
    },
    {
      sent: b"CONNECT {\"verbose\":false,\"headers\":true}\r\nCONNECT {\"headers\":false}\r\nSUB a 1\r\nCONNECT {\"headers\":true,\"no_responders\":true}\r\nSUB in.* 2\r\nPUB svc in.x 1\r\nx\r\nPING\r\n",
      want: b"HMSG in.x 2 35 35\r\nNATS/1.0 503\r\nNats-Subject: svc\r\n\r\n\r\nPONG\r\n",
    },
  ]
  for item in cases {
    let got = exchange(srv.port, item.sent, item.want.len())?
    assert got.data == item.want, f"{shown(item.sent)} gave {shown(got.data)}"
    assert ! got.closed, shown(item.sent)
  }

  let _ = srv.handle.cancel()
}

test a_queue_group_passes_over_a_publisher_without_echo { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let other = connect_sub(srv.port, "jobs", "workers")?
  let quiet = client.connect("127.0.0.1", srv.port)?
  let _ = quiet.conn.send(b"CONNECT {\"echo\":false}\r\nSUB jobs workers 1\r\n", timeout: 3 * 1s)?
  let ready = client.ping(quiet)?
  let _ = publish_many(ready, "jobs", 3)?
  let got = read_messages(other.client, 3)?
  assert got.payloads == [b"m0", b"m1", b"m2"]
  let _ = expect_quiet(client.ping(ready)?)?
  let _ = client.close(ready)?
  let _ = client.close(got.client)?
  let _ = srv.handle.cancel()
}

test full_payloads_may_be_pipelined { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let sub = connect_sub(srv.port, "a", null)?
  let publisher = client.connect("127.0.0.1", srv.port)?
  let payload = b"z".repeat(frame.MAX_PAYLOAD)?
  let one = frame.encode_pub("a", null, payload)
  # All but the end of a frame first, so that the next read holds that end and
  # the start of another frame.
  let cut = one.len() - 7
  let _ = publisher.conn.send(one[..cut], timeout: 5 * 1s)?
  let _ = time.sleep(200 * 1ms)
  let _ = publisher.conn.send(bytes.concat([one[cut..], one]), timeout: 5 * 1s)?
  let got = read_messages(sub.client, 2)?
  assert got.payloads == [payload, payload]
  let _ = client.close(client.ping(publisher)?)?
  let _ = client.close(got.client)?
  let _ = srv.handle.cancel()
}

## Drops one slow consumer of a broker whose stderr is as `redirect` says.
proc drop_with_stderr(root: Path, redirect: Str) {
  let sh = process.which("sh")?
  let xsh = process.which("xsh")?
  let script = f"exec \"$@\" {redirect}"
  let cmd = process.command_argv(
    sh,
    ["sh", "-c", script, "sh", f"{xsh}", f"{root / p"src/server.xsh"}", "serve", "127.0.0.1", "0", "--max-pending=1048576"],
  )
  let handle = process.spawn_duplex(cmd, lifetime: 60 * 1s)?
  let line = handle.read_stdout_line(256, timeout: 5 * 1s)?
  if line == null { fail "broker did not print READY" }
  let port = (line as Str).split(" ")[1].parse_int_decimal()?
  let stalled = connect_sub(port, "large", null)?
  var pub = client.connect("127.0.0.1", port)?
  let payload = b"z".repeat(1048576)?
  for _ in range(16) {
    pub = client.ping(client.publish(pub, "large", null, payload)?)?
  }

  # The stalled peer was dropped, so its stream ends early.
  var cur = stalled.client
  var count = 0
  loop {
    guard let got = client.next_msg(cur) else { break }
    cur = got.client
    count += 1
  }

  if count >= 16 { fail "no peer was dropped" }
  let _ = client.close(client.ping(pub)?)?
  let _ = handle.cancel()
  Ok(())
}

test dropping_a_peer_needs_no_stderr { |ctx|
  let _ = drop_with_stderr(ctx.core_dir, "2>&-")?
  if p"/dev/full".exists() { let _ = drop_with_stderr(ctx.core_dir, "2>/dev/full")? }
}

type Pair = {client: client.Client, server: TcpConnection}

## A client whose server is this test, so that the test decides what arrives together.
proc scripted(sent: Bytes) -> Result[Pair, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  let conn = net.connect("127.0.0.1", listener.port, timeout: 3 * 1s)?
  let server = listener.accept(timeout: 3 * 1s)?
  let _ = server.send(sent, timeout: 3 * 1s)?
  let _ = listener.close()
  Ok({client: client.Client(conn:, buf: b"", next_sid: 1, inbox_n: 1), server: server})
}

test ping_keeps_messages_that_arrive_before_pong {
  let pair = scripted(
    b"+OK\r\nMSG a 1 1\r\nx\r\nINFO {\"a\": 1, \"b\": 2}\r\nMSG a 1 r 1\r\ny\r\nPONG\r\nMSG a 1 1\r\nz\r\n",
  )?
  let ready = client.ping(pair.client)?
  let got = read_messages(ready, 3)?
  assert got.payloads == [b"x", b"y", b"z"]
  let _ = expect_quiet(got.client)?
  let _ = client.close(got.client)
  let _ = pair.server.close()
}

test next_msg_passes_over_a_buffered_pong {
  let pair = scripted(b"MSG a 1 1\r\nx\r\nPONG\r\nPONG\r\nPING\r\nMSG a 1 1\r\ny\r\n")?
  let got = read_messages(pair.client, 2)?
  assert got.payloads == [b"x", b"y"]
  assert pair.server.recv(64, timeout: 3 * 1s)? == b"PONG\r\n"
  let _ = client.close(got.client)
  let _ = pair.server.close()
}

test client_reports_a_server_error {
  let pair = scripted(b"-ERR 'Permissions Violation for Publish with Reply of \"_R_.b\" and more words'\r\nPONG\r\n")?
  match client.ping(pair.client) {
    Ok(_) => test.fail("the server error was passed over")
    Err(failure) => assert failure.message.starts_with("server error: 'Permissions Violation")
  }

  let _ = client.close(pair.client)
  let _ = pair.server.close()
}

test ping_keeps_a_bounded_amount { |ctx|
  let srv = start_broker(ctx.core_dir)?
  let sub = connect_sub(srv.port, "a", null)?
  let payload = b"z".repeat(1048576)?
  for _ in range(8) {
    let _ = client.publish(sub.client, "a", null, payload)?
  }

  match client.ping(sub.client) {
    Ok(_) => test.fail("more than the limit was kept")
    Err(failure) => assert failure.message == "too many messages before PONG"
  }

  let _ = client.close(sub.client)
  let _ = srv.handle.cancel()
}

# The runtime tells how much of a send went out only in words. This broker is
# given other words to look for, as after a release that changes them.
test a_send_count_that_cannot_be_read_closes_the_peer { |ctx|
  let source = ctx.temp_root / p"src"
  source.mkdir()
  for name in ["broker", "frame", "options", "outbox", "server"] {
    let text = (ctx.core_dir / p"src" / f"{name}.xsh").read_text()?
    let changed = if name == "outbox" {
      text.replace("words[0] != \"send:\"", with: "words[0] != \"other:\"")
    } else {
      text
    }
    assert name != "outbox" or changed != text
    (source / f"{name}.xsh").write(changed)
  }

  let srv = start_broker(ctx.temp_root)?
  let stalled = connect_sub(srv.port, "large", null)?
  let healthy = connect_sub(srv.port, "small", null)?
  var pub = client.connect("127.0.0.1", srv.port)?
  let filler = b"z".repeat(1048572)?
  # Far below the default limit of 64 MiB, so nothing else ends this peer.
  for i in range(24) {
    pub = client.publish(pub, "large", null, bytes.concat([bytes.pack_le(i, 4)?, filler]))?
    pub = client.ping(pub)?
  }

  # Whole messages in order, then the cut one, then the end of the stream.
  var cur = stalled.client
  var count = 0
  var ended = ""
  while ended.is_empty() {
    match client.next_msg(cur) {
      Ok(got) => {
        assert got.frame.payload[..4] == bytes.pack_le(count, 4)?
        assert got.frame.payload[4..] == filler
        count += 1
        cur = got.client
      }
      Err(failure) => ended = failure.message
    }
  }

  assert count < 22
  assert ended == "connection closed by server", ended
  let _ = client.publish(pub, "small", null, b"on")?
  let got = client.next_msg(healthy.client)?
  assert got.frame.payload == b"on"
  let _ = client.close(cur)
  let _ = client.close(got.client)?
  let _ = client.close(pub)?
  let _ = srv.handle.cancel()
}
