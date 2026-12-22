##! Backend that replays a script of canned frames, for replies that a real
##! server does not give on request.
##!
##! Usage: xsh replay_server.xsh DIR
##! DIR/script.json is a list of steps. A step reads client messages until
##! one of the kind `after` arrived (empty: the startup packet), then sends
##! `send` (base64), with a pause after the first `split` bytes if that is not 0.
##! A step with `after` "cancel" takes a second connection instead, reads one
##! CancelRequest and closes it. Then the server reads to the end of the connection. It
##! writes its port to DIR/port.txt and, if no step was left over, what it read to DIR/seen.txt.

type Step = {after: Str, send: Str, split: Int}

proc exactly(conn: TcpConnection, want: Int) -> Result[Bytes] {
  var got = b""
  while got.len() < want {
    let chunk = conn.recv(want - got.len(), timeout: 5s) ?? b""
    fail "the client is gone" when chunk.is_empty()
    got = bytes.concat([got, chunk])
  }

  got
}

proc message(conn: TcpConnection, headed: Bool) -> Result[Str] {
  let kind = if headed { exactly(conn, 1)?.utf8()? } else { "startup " }
  let length = bytes.unpack_be(exactly(conn, 4)?, 4)?
  let body = exactly(conn, length - 4)?
  if headed { kind } else { kind + body.hex() }
}

proc main(...argv: List[Str]) {
  let dir = fp"{argv[0]}"
  let steps = json.decode((dir / p"script.json").read_text()?)?.require(List[Step])?
  let listener = net.listen("127.0.0.1", 0)?
  (dir / p"port.txt").write(f"{listener.port}\n")
  let conn = listener.accept()?
  let seen = collect {
    for step in steps {
      if step.after == "cancel" {
        let second = listener.accept(timeout: 5s) ?? { |_| return }
        yield "cancel " + exactly(second, 16)?.hex()
        second.close()
        continue
      }

      loop {
        let kind = message(conn, step.after != "") ?? { |_| return }
        yield kind
        break when kind == step.after or step.after == ""
      }

      let data = step.send.base64_decode()?
      if step.split > 0 {
        conn.send(data[..step.split])
        time.sleep(30ms)
      }

      conn.send(data[step.split..])
    }

    while let Ok(kind) = message(conn, true) { yield kind }
  }

  (dir / p"seen.txt").write(seen.join("\n"))
}
