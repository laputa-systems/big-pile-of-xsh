##! xnats broker entry point: INFO handshake, CONNECT, PUB/SUB, PING/PONG.
#
# Run: `xsh src/server.xsh serve 127.0.0.1 0` (port 0 picks a free port;
# the bound port is printed as `READY <port>` on stdout).
# (design notes: see projects/xnats/README.md)

use broker
use frame

# Server configuration.
type Config = {host: Str, port: Int, version: Str, max_payload: Int}

# Builds the INFO frame sent on connect.
pure info_frame(cfg: Config) -> Bytes {
  bytes.concat(
    [
      bytes.from_text(
        f"INFO {{\"server_id\":\"xnats-1\",\"server_name\":\"xnats\",\"version\":\"{cfg.version}\",\"host\":\"{cfg.host}\",\"port\":{cfg.port},\"max_payload\":{cfg.max_payload},\"auth_required\":false,\"tls_required\":false,\"go\":\"\",\"lang\":\"xsh\",\"proto\":1}}",
      ),
      b"\r\n",
    ],
  )
}

# Sends bytes on a connection, returning false on failure.
proc send_or(conn: TcpConnection, data: Bytes) [net, error] -> Bool {
  match conn.send(data, timeout: 2 * 1s) {
    Ok(_) => true
    else => false
  }
}

# Parses a CONNECT JSON line; returns true when it parses as a JSON object.
pure connect_ok(text: Str) -> Bool {
  return false when text.is_empty()
  match json.decode(text) {
    Ok(_) => true
    else => false
  }
}

# Parses an optional UNSUB max_msgs token like the Go server's parseSize:
# one to nine decimal digits; anything else means "unsubscribe now" (0).
pure parse_max_msgs(token: Str) -> Int {
  let length = token.byte_len()
  return 0 when length < 1 or length > 9
  var i = 0
  var value = 0
  while i < length {
    let code = token.byte_at(i) ?? -1
    return 0 when code < 48 or code > 57
    value = value * 10 + (code - 48)
    i = i + 1
  }

  value
}

# Handles one parsed frame for a connection. Returns a new state, the
# bytes to send back to the publishing connection (usually empty), and
# whether the connection should be closed.
## Result of handling one client frame.
export type HandleResult = {state: broker.BrokerState, out: Bytes, close: Bool}

proc handle_client_frame(state: broker.BrokerState, conn_id: Int, fr: frame.Frame) [net, error] -> HandleResult {
  match fr.kind {
    "PING" => {
      state: {
        next_conn_id: state.next_conn_id,
        subs: state.subs,
        conns: state.conns,
        published: state.published,
        delivered: state.delivered,
        pinged: state.pinged + 1,
        queue_cursors: state.queue_cursors,
      },
      out: b"PONG\r\n",
      close: false,
    }
    "CONNECT" => {
      if connect_ok(fr.tokens[1]) {
        {
          state: {
            next_conn_id: state.next_conn_id,
            subs: state.subs,
            conns: state.conns,
            published: state.published,
            delivered: state.delivered,
            pinged: state.pinged,
            queue_cursors: state.queue_cursors,
          },
          out: b"",
          close: false,
        }
      } else {
        {state: state, out: b"-ERR 'CONNECT' malformed JSON\r\n", close: true}
      }
    }
    "SUB" => {
      guard fr.tokens.len() >= 3 else { return {state: state, out: b"-ERR 'SUB' bad format\r\n", close: true} }
      guard fr.tokens.len() <= 4 else { return {state: state, out: b"-ERR 'SUB' bad format\r\n", close: true} }
      let sid_token = if fr.tokens.len() == 4 { fr.tokens[3] } else { fr.tokens[2] }
      let sid = if let Ok(n) = sid_token.parse_int_decimal() { n } else { 0 }
      return {state: state, out: b"-ERR 'SUB' bad sid\r\n", close: true} when sid <= 0
      let queue: Str? = if fr.tokens.len() == 4 { fr.tokens[2] } else { null }
      {state: broker.add_sub(state, conn_id, fr.tokens[1], queue, sid).state, out: b"", close: false}
    }
    "UNSUB" => {
      guard fr.tokens.len() >= 2 and fr.tokens.len() <= 3 else {
        return {state: state, out: b"-ERR 'UNSUB' bad format\r\n", close: true}
      }
      let sid = if let Ok(n) = fr.tokens[1].parse_int_decimal() { n } else { 0 }
      let max_msgs = if fr.tokens.len() == 3 { parse_max_msgs(fr.tokens[2]) } else { 0 }
      {state: broker.unsub(state, conn_id, sid, max_msgs), out: b"", close: false}
    }
    "PUB" => {
      guard fr.tokens.len() >= 3 else { return {state: state, out: b"-ERR 'PUB' bad format\r\n", close: true} }
      {state: state, out: b"", close: false}
    }
    "QUIT" => {state: state, out: b"", close: true}
    else => {state: state, out: bytes.from_text(f"-ERR '{fr.kind}' unknown protocol op\r\n"), close: true}
  }
}

## Delivery outcome for one published message.
export type DeliverResult = {state: broker.BrokerState, delivered: Int}

proc deliver(state: broker.BrokerState, subject: Str, reply_to: Str?, payload: Bytes) -> DeliverResult {
  let route = broker.select_deliveries(state, subject)
  var delivered = 0
  var current = route.state
  for sub in route.targets {
    for entry in current.conns {
      if entry.id == sub.conn_id {
        if send_or(entry.conn, frame.encode_msg(subject, sub.sid, reply_to, payload)) {
          delivered += 1
        } else {
          let _ = entry.conn.close()
          current = broker.remove_conn(current, entry.id)
        }

        break
      }
    }
  }

  {
    state: {
      next_conn_id: current.next_conn_id,
      subs: current.subs,
      conns: current.conns,
      published: current.published,
      delivered: current.delivered + delivered,
      pinged: current.pinged,
      queue_cursors: current.queue_cursors,
    },
    delivered: delivered,
  }
}

type Poll = {state: broker.BrokerState, active: Bool}

# Polls every live connection once.
proc poll_conns(state: broker.BrokerState) -> Poll {
  var active = false
  var cur = state
  for c in state.conns {
    if cur.conns.len() != state.conns.len() {
      continue when c.id not in [item.id for item in cur.conns]
    }

    var removed = false
    if let Ok(data) = c.conn.recv(65536, timeout: 0 * 1ms) {
      active = true
      if data.is_empty() {
        let _ = c.conn.close()
        cur = broker.remove_conn(cur, c.id)
        removed = true
      } else if c.buf.len() + data.len() > broker.MAX_BUFFER {
        let _ = c.conn.close()
        cur = broker.remove_conn(cur, c.id)
        removed = true
      } else {
        var rest = bytes.concat([c.buf, data])
        var done = false
        while ! done {
          if let Ok(frame_opt) = frame.parse_frame(rest) {
            if frame_opt == null {
              done = true
            } else {
              let fr = frame_opt
              let res = handle_client_frame(cur, c.id, fr)
              cur = res.state
              let sent = res.out.is_empty() or send_or(c.conn, res.out)
              if res.close or ! sent {
                let _ = c.conn.close()
                cur = broker.remove_conn(cur, c.id)
                removed = true
                done = true
              } else if fr.kind == "PUB" and fr.tokens.len() >= 3 {
                let reply_to: Str? = if fr.tokens.len() == 4 { fr.tokens[2] } else { null }
                let d = deliver(cur, fr.tokens[1], reply_to, fr.payload)
                if d.state.conns.len() != cur.conns.len() {
                  removed = c.id not in [item.id for item in d.state.conns]
                  done = removed
                }

                cur = d.state
              }

              if ! done {
                rest = rest[fr.consumed..]
                if fr.consumed == 0 { done = true }
              }
            }
          } else {
            let _ = c.conn.close()
            cur = broker.remove_conn(cur, c.id)
            removed = true
            done = true
          }
        }

        if ! removed and (! rest.is_empty() or ! c.buf.is_empty()) {
          let updated: List[broker.ConnState] = collect {
            for entry in cur.conns {
              if entry.id == c.id {
                yield {id: entry.id, conn: entry.conn, buf: rest, connected: entry.connected}
              } else {
                yield entry
              }
            }
          }

          cur = {
            next_conn_id: cur.next_conn_id,
            subs: cur.subs,
            conns: updated,
            published: cur.published,
            delivered: cur.delivered,
            pinged: cur.pinged,
            queue_cursors: cur.queue_cursors,
          }
        }
      }
    }
  }

  {state: cur, active: active}
}

cli main serve(host: Str, port: Int) [net, time, error, io] -> Result[Int, Error] {
  let listener = net.listen(host, port)?
  print "READY ${listener.port}"
  io.flush_stdout()
  let cfg: Config = Config(host:, port: listener.port, version: "0.1.0", max_payload: frame.MAX_PAYLOAD)
  var state = broker.broker_init()
  let deadline = time.monotonic()? + 300000000000
  var running = true
  while running {
    var accepted = false
    if let Ok(conn) = listener.accept(timeout: 0 * 1ms) {
      accepted = true
      let id = state.next_conn_id
      if ! send_or(conn, info_frame(cfg)) {
        let _ = conn.close()
        continue
      }

      state = {
        next_conn_id: state.next_conn_id + 1,
        subs: state.subs,
        conns: state.conns.push({id: id, conn: conn, buf: b"", connected: false}),
        published: state.published,
        delivered: state.delivered,
        pinged: state.pinged,
        queue_cursors: state.queue_cursors,
      }
    }

    let poll = poll_conns(state)?
    state = poll.state
    if time.monotonic()? >= deadline { running = false }
    if running and ! accepted and ! poll.active {
      time.sleep(time.millis(broker.POLL_IDLE_MS))
    }
  }

  listener.close()
  print f"STATS published={state.published} delivered={state.delivered} pinged={state.pinged}"
  io.flush_stdout()
  Ok(0)
}
