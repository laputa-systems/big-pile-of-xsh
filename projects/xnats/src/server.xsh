##! xnats broker entry point: INFO handshake, CONNECT, PUB/SUB, PING/PONG.
#
# Single-threaded poll loop. `cli main` runs exactly once (a plain top-level
# script re-runs its top level in this XSH pin; see probes/probe_cli_main).
# Run: `xsh src/server.xsh serve 127.0.0.1 0` (port 0 picks a free port;
# the bound port is printed as `READY <port>` on stdout).
# (design notes: see projects/xnats/README.md)

use frame as frame
use broker as broker

# Server configuration.
type Config = {host: Str, port: Int, version: Str, max_payload: Int}

# Builds the INFO frame sent on connect.
pure info_frame(cfg: Config) -> Bytes {
  bytes.concat(
    [
      bytes.from_text(
        f"INFO {{'server_id':'xnats-1','server_name':'xnats','version':'{cfg.version}','host':'{cfg.host}','port':{cfg.port},'max_payload':{cfg.max_payload},'auth_required':false,'tls_required':false,'go':'','lang':'xsh','proto':1}}",
      ),
      b"\r\n",
    ],
  )
}

# Sends bytes on a connection, returning false on failure.
proc send_or(conn: TcpConnection, data: Bytes) [net, error] -> Bool {
  match conn.send(data, timeout: time.seconds(2)) {
    Ok(_) => true
    else => false
  }
}

# Parses a CONNECT JSON line; returns true when it parses as a JSON object.
pure connect_ok(text: Str) -> Bool {
  if text.is_empty() { return false }
  match json.decode(text) {
    Ok(_) => true
    else => false
  }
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
          },
          out: b"",
          close: false,
        }
      } else {
        {state: state, out: b"-ERR 'CONNECT' malformed JSON\r\n", close: true}
      }
    }
    "SUB" => {
      if fr.tokens.len() < 3 { return {state: state, out: b"-ERR 'SUB' bad format\r\n", close: true} }
      let sid = match fr.tokens[2].parse_int_decimal() {
        Ok(n) => n,
        else => 0,
      }
      if sid <= 0 { return {state: state, out: b"-ERR 'SUB' bad sid\r\n", close: true} }
      let queue: Str? = if fr.tokens.len() > 3 { fr.tokens[3] } else { null }
      {state: broker.add_sub(state, conn_id, fr.tokens[1], queue).state, out: b"", close: false}
    }
    "UNSUB" => {
      if fr.tokens.len() < 2 { return {state: state, out: b"-ERR 'UNSUB' bad format\r\n", close: true} }
      let sid = match fr.tokens[1].parse_int_decimal() {
        Ok(n) => n,
        else => 0,
      }
      {state: broker.drop_sub(state, conn_id, sid), out: b"", close: false}
    }
    "PUB" => {
      if fr.tokens.len() < 3 { return {state: state, out: b"-ERR 'PUB' bad format\r\n", close: true} }
      let new_state = {
        next_conn_id: state.next_conn_id,
        subs: state.subs,
        conns: state.conns,
        published: state.published + 1,
        delivered: state.delivered,
        pinged: state.pinged,
      }
      {state: new_state, out: b"", close: false}
    }
    "QUIT" => {state: state, out: b"", close: true}
    else => {state: state, out: bytes.from_text(f"-ERR '{fr.kind}' unknown protocol op\r\n"), close: true}
  }
}

## Delivery outcome for one published message.
export type DeliverResult = {state: broker.BrokerState, delivered: Int}

proc deliver(state: broker.BrokerState, subject: Str, reply_to: Str?, payload: Bytes) [net, error] -> DeliverResult {
  var delivered = 0
  var queue_seen: List[Str] = []
  for sub in state.subs {
    if ! broker.subject_matches(sub.subject, subject) { continue }
    if sub.queue != null {
      let q = sub.queue ?? ""
      if q in queue_seen { continue }
      queue_seen = queue_seen.push(q)
    }

    for entry in state.conns {
      if entry.id == sub.conn_id {
        let _ = send_or(entry.conn, frame.encode_msg(subject, sub.sid, reply_to, payload))
        delivered = delivered + 1
        break
      }
    }
  }

  {
    state: {
      next_conn_id: state.next_conn_id,
      subs: state.subs,
      conns: state.conns,
      published: state.published,
      delivered: state.delivered + delivered,
      pinged: state.pinged,
    },
    delivered: delivered,
  }
}

# Polls every live connection once.
proc poll_conns(state: broker.BrokerState) [net, error] -> broker.BrokerState {
  var cur = state
  var i = 0
  while i < cur.conns.len() {
    let c = cur.conns[i]
    var removed = false
    match c.conn.recv(65536, timeout: time.millis(0)) {
      Ok(data) => {
        if data.is_empty() {
          let _ = c.conn.close()
          cur = broker.remove_conn(cur, c.id)
          removed = true
        } else if bytes.concat([c.buf, data]).len() > broker.MAX_BUFFER {
          let _ = c.conn.close()
          cur = broker.remove_conn(cur, c.id)
          removed = true
        } else {
          var rest = bytes.concat([c.buf, data])
          var done = false
          while ! done {
            match frame.parse_frame(rest) {
              Ok(frame_opt) => {
                if frame_opt == null {
                  done = true
                } else {
                  let fr = frame_opt ?? {kind: "", tokens: [], payload: b"", consumed: 0}
                  let res = handle_client_frame(cur, c.id, fr)
                  cur = res.state
                  if ! res.out.is_empty() { let _ = send_or(c.conn, res.out) }
                  if res.close {
                    let _ = c.conn.close()
                    cur = broker.remove_conn(cur, c.id)
                    removed = true
                    done = true
                  } else if fr.kind == "PUB" and fr.tokens.len() >= 3 {
                    let reply_to: Str? = if fr.tokens.len() == 4 { fr.tokens[2] } else { null }
                    let d = deliver(cur, fr.tokens[1], reply_to, fr.payload)
                    cur = d.state
                  }

                  if ! done {
                    rest = rest[fr.consumed..]
                    if fr.consumed == 0 { done = true }
                  }
                }
              }
              Err(_) => {
                let _ = c.conn.close()
                cur = broker.remove_conn(cur, c.id)
                removed = true
                done = true
              }
            }
          }

          if ! removed and rest.len() > 0 {
            var updated: List[broker.ConnState] = []
            for entry in cur.conns {
              if entry.id == c.id {
                updated = updated.push({id: entry.id, conn: entry.conn, buf: rest, connected: entry.connected})
              } else {
                updated = updated.push(entry)
              }
            }

            cur = {
              next_conn_id: cur.next_conn_id,
              subs: cur.subs,
              conns: updated,
              published: cur.published,
              delivered: cur.delivered,
              pinged: cur.pinged,
            }
          }
        }
      }
      Err(_) => {}
    }

    if ! removed { i = i + 1 }
  }

  cur
}

cli main serve(host: Str, port: Int) [net, time, error, io] -> Result[Int, Error] {
  let listener = net.listen(host, port)?
  print "READY ${listener.port}"
  io.flush_stdout()?
  let cfg: Config = {host: host, port: listener.port, version: "0.1.0", max_payload: frame.MAX_PAYLOAD}
  var state = broker.broker_init()
  let deadline = time.monotonic()? + 300000000000
  var running = true
  while running {
    match listener.accept(timeout: time.millis(0)) {
      Ok(conn) => {
        let id = state.next_conn_id
        let _ = send_or(conn, info_frame(cfg))
        state = {
          next_conn_id: state.next_conn_id + 1,
          subs: state.subs,
          conns: state.conns.push({id: id, conn: conn, buf: b"", connected: false}),
          published: state.published,
          delivered: state.delivered,
          pinged: state.pinged,
        }
      }
      else => {}
    }

    state = poll_conns(state)?
    if time.monotonic()? >= deadline { running = false }
    if state.conns.is_empty() and time.monotonic()? < deadline {
      time.sleep(time.millis(broker.POLL_IDLE_MS))?
    }
  }

  listener.close()?
  print f"STATS published={state.published} delivered={state.delivered} pinged={state.pinged}"
  io.flush_stdout()?
  Ok(0)
}
