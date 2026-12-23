##! Drives one client session from commands on stdin, one line of answer each,
##! for the comparison with nats.go in oracle/session_test.go.
use headers
use session

pure hex(data: Bytes) -> Str {
  if data.is_empty() { "-" } else { data.hex() }
}

pure shown(message: session.Message) -> Str {
  f"MSG {message.sid} {message.subject} {message.reply_to ?? "-"} {hex(message.header)} {hex(message.payload)}"
}

pure phase(status: session.Phase) -> Str {
  match status {
    session.Connected => "connected"
    session.Reconnecting => "reconnecting"
    session.Draining => "draining"
    session.Closed => "closed"
  }
}

type Done = {session: session.Session, text: Str}

pure plain(changed: session.Session) -> Done {
  {session: changed, text: "ok"}
}

proc obey(now: session.Session, words: List[Str]) -> Result[Done, Error] {
  match words[0] {
    "sub" => plain(session.subscribe(now, words[1], queue: if words.len() > 2 { words[2] } else { null })?)
    "unsub" => plain(session.unsubscribe(now, words[1] as Int, limit: words[2] as Int)?)
    "pub" => plain(session.publish(now, words[1], bytes.from_text(words[2]))?)
    # One payload of this many bytes, for filling the buffer.
    "fill" => plain(session.publish(now, words[1], b"z".repeat(words[2] as Int)?)?)
    "hpub" => plain(
      session.publish(
        now,
        words[1],
        bytes.from_text(words[2]),
        fields: [headers.Field(name: words[3], value: words[4])],
      )?,
    )
    "next" => {
      let got = session.next_message(now, words[1] as Int)?
      let message = got.message
      Done(got.session, if message == null { "none" } else { shown(message) })
    }
    "flush" => {
      let got = session.flush(now, words[1] as Int)?
      Done(got.session, if got.ok { "ok" } else { "late" })
    }
    "request" => {
      let got = session.request(now, words[1], bytes.from_text(words[2]), words[3] as Int)?
      let text = match got.reply {
        session.Answered(message) => f"answer {hex(message.payload)}",
        session.NobodyThere => "nobody",
        session.TimedOut => "timeout",
        session.Ended => "ended",
      }
      Done(session: got.session, text:)
    }
    "drain" => {
      let got = session.drain(now, words[1] as Int)?
      Done(got.session, if got.ok { "ok" } else { "late" })
    }
    "close" => {
      let got = session.close(now, words[1] as Int)?
      Done(got.session, if got.ok { "ok" } else { "late" })
    }
    else => Done(
      now,
      f"{phase(now.status)} reconnects={now.reconnects} attempts={now.attempts} pending={now.pending_bytes} kept={now.kept_count}",
    )
  }
}

proc answer(text: Str) {
  print $text
  io.flush_stdout()
}

cli main(port: Int, wait_ms = 2000, max_reconnects = 60, buffer = 8388608) [net, env, time, error, io] {
  var now = session.open("127.0.0.1", port, session.Rules(wait_ms:, max_reconnects:, buffer:))?
  answer("open")
  loop {
    let line = io.stdin_line()?
    break when line.is_empty()
    match obey(now, line.split(" ")) {
      Ok(done) => {
        now = done.session
        answer(done.text)
      }
      Err(failure) => answer(f"error {failure.message}")
    }
  }
}
