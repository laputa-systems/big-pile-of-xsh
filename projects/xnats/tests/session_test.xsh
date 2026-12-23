##! The client that outlives its connection, against the XSH broker, and header
##! blocks. What nats.go does in the same place is compared in
##! oracle/session_test.go.
use client
use headers
use session

type Broker = {handle: ProcessHandle, port: Int}

proc start(root: Path, port: Int) -> Result[Broker, Error] {
  let xsh = process.which("xsh")?
  let command = process.command_argv(xsh, [f"{xsh}", f"{root / p"src/server.xsh"}", "serve", "127.0.0.1", f"{port}"])
  let handle = process.spawn_duplex(command, lifetime: 60 * 1s)?
  let line = handle.read_stdout_line(256, timeout: 5 * 1s)?
  if line == null { fail "broker did not print READY" }
  Ok({handle: handle, port: (line as Str).split(" ")[1].parse_int_decimal()?})
}

proc connected(port: Int, rules: session.Rules) -> Result[session.Session, Error] {
  session.open("127.0.0.1", port, rules)
}

pure payload(got: session.Next) -> Bytes {
  let message = got.message
  if message == null { b"nothing" } else { message.payload }
}

test a_session_survives_its_broker { |ctx|
  let first = start(ctx.core_dir, 0)?
  var here = connected(first.port, session.Rules(wait_ms: 50, buffer: 50))?
  here = session.subscribe(here, "a.*")?
  here = session.subscribe(here, "b")?
  here = session.unsubscribe(here, here.subs[1].sid, limit: 2)?
  here = session.publish(here, "b", b"one")?
  let one = session.next_message(here, 3000)?
  assert payload(one) == b"one"
  let _ = first.handle.cancel()
  let gone = session.next_message(one.session, 30)?
  assert gone.message == null
  assert gone.session.status is .Reconnecting
  here = session.publish(gone.session, "a.x", b"kept", fields: [headers.Field(name: "K", value: "v")])?
  here = session.publish(here, "b", b"two")?
  match session.publish(here, "b", b"three") {
    Ok(_) => test.fail("the buffer has no limit")
    Err(failure) => assert failure.message == "outbound buffer limit exceeded"
  }

  let second = start(ctx.core_dir, first.port)?
  let kept = session.next_message(here, 5000)?
  assert payload(kept) == b"kept"
  let message = kept.message
  if message != null { assert headers.first(headers.decode(message.header)?, "K") == "v" }
  let two = session.next_message(kept.session, 3000)?
  assert payload(two) == b"two"
  # That was the second message of `b`, counted across the two connections.
  assert [sub.subject for sub in two.session.subs] == ["a.*"]
  assert two.session.reconnects == 1
  here = session.publish(two.session, "b", b"three")?
  let flushed = session.flush(here, 3000)?
  assert flushed.ok
  assert session.next_message(flushed.session, 0)?.message == null
  let warned = session.flush(session.publish(flushed.session, "a", b"", reply_to: "r")?, 3000)?.session
  assert warned.last_error.is_empty()
  let _ = warned.link.conn.send(b"SUB a..b 9\r\n", timeout: 3 * 1s)?
  let told = session.flush(warned, 3000)?.session
  assert told.last_error == "'Invalid Subject'"
  let _ = session.close(told, 1000)?
  let _ = second.handle.cancel()
}

test a_session_gives_up { |ctx|
  let broker = start(ctx.core_dir, 0)?
  let here = connected(broker.port, session.Rules(wait_ms: 10, max_reconnects: 2))?
  let _ = broker.handle.cancel()
  let ended = session.next_message(here, 5000)?
  assert ended.message == null
  assert ended.session.status is .Closed
  assert ended.session.attempts == 2
  match session.publish(ended.session, "a", b"") {
    Ok(_) => test.fail("published on a closed session")
    Err(failure) => assert failure.message == "connection closed"
  }
}

test requests_end_in_one_of_three_ways { |ctx|
  let broker = start(ctx.core_dir, 0)?
  let service = session.subscribe(connected(broker.port, session.Rules())?, "service")?
  var here = connected(broker.port, session.Rules())?
  here = session.subscribe(here, "other")?
  let ready = session.flush(service, 3000)?.session
  let nobody = session.request(here, "nobody", b"?", 3000)?
  assert nobody.reply is .NobodyThere
  let late = session.request(nobody.session, "service", b"first", 100)?
  assert late.reply is .TimedOut
  let asked = session.next_message(ready, 3000)?
  let request = asked.message
  if request == null { test.fail("no request") }
  # The late answer, and a message that has to wait for `next_message`.
  var answering = session.publish(asked.session, request?.reply_to ?? "", b"late")?
  answering = session.publish(answering, "other", b"meanwhile")?
  answering = session.flush(answering, 3000)?.session
  let again = session.request(late.session, "nobody", b"?", 3000)?
  assert again.reply is .NobodyThere
  let other = session.next_message(again.session, 3000)?
  assert payload(other) == b"meanwhile"
  assert session.next_message(other.session, 50)?.message == null
  let _ = broker.handle.cancel()
}

test a_drain_keeps_what_has_come { |ctx|
  let broker = start(ctx.core_dir, 0)?
  var here = session.subscribe(connected(broker.port, session.Rules())?, "a")?
  for i in range(5) { here = session.publish(here, "a", bytes.from_text(f"{i}"))? }
  let drained = session.drain(here, 3000)?
  assert drained.ok
  assert session.subscribe(drained.session, "b") is Err(_)
  here = session.publish(drained.session, "a", b"nobody hears this")?
  for i in range(5) {
    let got = session.next_message(here, 0)?
    assert payload(got) == bytes.from_text(f"{i}")
    here = got.session
  }

  let closed = session.close(here, 3000)?
  assert closed.ok
  assert closed.session.kept.is_empty()
  let _ = broker.handle.cancel()
}

# The server that never answers is this test, which only listens.
test a_silent_server_ends_the_handshake {
  let listener = net.listen("127.0.0.1", 0)?
  let before = time.monotonic()?
  assert client.handshake("127.0.0.1", listener.port, 300) is Err(_)
  let took = (time.monotonic()? - before) / 1000000
  assert took >= 300 and took < 2500, f"{took}"
  let _ = listener.close()
}

test info_sets_the_limits {
  let listener = net.listen("127.0.0.1", 0)?
  let conn = net.connect("127.0.0.1", listener.port, timeout: 3 * 1s)?
  let plain = client.Client(conn:, buf: b"", next_sid: 1, inbox_n: 1)
  let told = client.informed(plain, "{\"headers\": true, \"max_payload\": 3}")?
  assert told.headers and told.max_payload == 3
  let _ = client.publish(told, "a", null, b"abc")?
  match client.publish(told, "a", null, b"abcd") {
    Ok(_) => test.fail("larger than the server takes")
    Err(failure) => assert failure.message == "maximum payload exceeded"
  }

  let older = client.informed(told, "{}")?
  assert ! older.headers and older.max_payload == 1048576
  for bad in ["", "[]", "{\"max_payload\": \"3\"}", "{\"max_payload\": 1.5}"] {
    assert client.informed(plain, bad) is Err(_), bad
  }

  let _ = conn.close()
  let _ = listener.close()
}

# `TestHeaderCodec` compares 2,000 more with nats.go.
test header_blocks {
  let fields = [headers.Field(name: "A", value: " b\r\nc\t"), headers.Field(name: "A", value: "")]
  let block = headers.encode(fields)?
  assert block == b"NATS/1.0\r\nA: b  c\r\nA: \r\n\r\n"
  assert headers.decode(block)?.fields == [headers.Field(name: "A", value: "b  c"), headers.Field(name: "A", value: "")]
  assert headers.encode([])? == b""
  for name in ["", "a b", "a:b", "é"] { assert headers.encode([headers.Field(name:, value: "")]) is Err(_), name }
  let status = headers.decode(b"NATS/1.0 503 No Responders\r\n\r\n")?
  assert status.status == "503" and status.description == "No Responders"
  for bad in [
    b"",
    b"NATS/1.0",
    b"NATS/1.0\r\n",
    b"NATS/1.0 5\r\n\r\n",
    b"NATS/1.0\r\nA\r\n\r\n",
    b"NATS/1.0\r\nA: \xff\r\n\r\n",
  ] {
    assert headers.decode(bad) is Err(_), bad.hex()
  }
}
