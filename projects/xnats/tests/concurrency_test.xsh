##! Native regression tests for the loopback poll contract and bounded worker facilities.

test bounded_loopback_poll_contract {
  let listener = net.listen("127.0.0.1", 0)?
  match listener.accept(timeout: 0 * 1ms) {
    Ok(_) => test.fail("empty listener accepted a connection")
    Err(_) => {}
  }

  let peer = net.connect("127.0.0.1", listener.port)?
  let conn = listener.accept(timeout: 2 * 1s)?
  match conn.recv(64, timeout: 0 * 1ms) {
    Ok(_) => test.fail("idle connection returned bytes")
    Err(_) => {}
  }

  let _ = peer.send(b"ready", timeout: 2 * 1s)?
  var payload = null
  var attempts = 0
  while payload == null and attempts < 2000 {
    if let Ok(bytes) = conn.recv(64, timeout: 0 * 1ms) {
      payload = bytes
    } else {
      attempts += 1
      time.sleep(1 * 1ms)
    }
  }

  let got = payload ?? b""
  if got != b"ready" { test.fail("sent bytes never became readable") }
  let _ = peer.close()
  var eof = false
  var close_attempts = 0
  while ! eof and close_attempts < 2000 {
    if let Ok(bytes) = conn.recv(64, timeout: 0 * 1ms) {
      eof = bytes.is_empty()
    } else {
      close_attempts += 1
      time.sleep(1 * 1ms)
    }
  }

  assert eof
  let _ = conn.close()
  let _ = listener.close()
}

test par_map_workers_accept_shared_listener {
  let listener = net.listen("127.0.0.1", 0)?
  let port = listener.port
  let peers: List[TcpConnection] = collect {
    for i in [0, 1, 2] {
      let conn = net.connect("127.0.0.1", port)?
      let _ = conn.send(bytes.from_text(f"c{i}"), timeout: 5 * 1s)?
      yield conn
    }
  }

  let got = [0, 1, 2] |> par-map(jobs: 3) { |_|
    let conn = listener.accept(timeout: 5 * 1s)?
    let bytes = conn.recv(16, timeout: 5 * 1s)?
    let _ = conn.close()
    bytes
  } |> collect()
  let names: List[Str] = collect {
    for payload in got {
      yield payload as Str
    }
  }
  assert names.len() == 3
  assert "c0" in names and "c1" in names and "c2" in names
  for peer in peers {
    let _ = peer.close()
  }

  let _ = listener.close()
}

test work_list_queue_dispatches_owner_pushes {
  let work = [1].to_queue()
  let done: List[Int] = collect {
    for result in work |> par-map(jobs: 1) { |value| value } {
      yield result
      if result < 3 { work.push(result + 1) }
    }
  }
  assert done == [1, 2, 3]
}
