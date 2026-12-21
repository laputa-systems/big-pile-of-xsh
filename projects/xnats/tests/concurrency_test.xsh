##! Native regression tests for the loopback poll contract and bounded worker facilities.

test bounded_loopback_poll_contract {
  let listener = net.listen("127.0.0.1", 0)?
  test.error_kind(listener.accept(timeout: 0 * 1ms), "net-timeout")

  let peer = net.connect("127.0.0.1", listener.port)?
  let conn = listener.accept(timeout: 2 * 1s)?
  test.error_kind(conn.recv(64, timeout: 0 * 1ms), "net-timeout")

  let _ = peer.send(b"R", timeout: 2 * 1s)?
  for expected in [b"R", b""] {
    let deadline = time.monotonic()? + 2000000000
    loop {
      let read = conn.recv(1, timeout: 0 * 1ms)
      if let Ok(data) = read {
        assert data == expected
        break
      }

      test.error_kind(read, "net-timeout")
      assert time.monotonic()? < deadline
    }

    if ! expected.is_empty() {
      let _ = peer.close()
    }
  }

  let _ = conn.close()
  let _ = listener.close()
}

test par_map_workers_accept_shared_listener {
  let listener = net.listen("127.0.0.1", 0)?
  let port = listener.port
  let peers: List[TcpConnection] = collect {
    for i in [0, 1, 2] {
      let conn = net.connect("127.0.0.1", port)?
      let _ = conn.send(bytes.from_text(f"{i}"), timeout: 5 * 1s)?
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
  assert "0" in names and "1" in names and "2" in names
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
