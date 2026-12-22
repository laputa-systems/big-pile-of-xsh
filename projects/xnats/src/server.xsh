##! xnats broker entry point: INFO handshake, CONNECT, PUB/SUB, PING/PONG.
#
# Run: `xsh src/server.xsh serve 127.0.0.1 0` (port 0 picks a free port;
# the bound port is printed as `READY <port>` on stdout).
# (design notes: see projects/xnats/README.md)

use broker
use frame
use outbox

# Send calls on one peer before the broker turns to the next one.
const FLUSH_SENDS = 16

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

# The broker state plus the queue of every peer that has bytes waiting.
type Live = {state: broker.BrokerState, out: Map[Int, outbox.Outbox]}

type Flushed = {box: outbox.Outbox, ok: Bool, moved: Bool}

# Offers queued bytes to the host without waiting for the peer. `ok` is false
# when the connection failed, or took a prefix of unknown length.
proc flush(conn: TcpConnection, queued: outbox.Outbox, now: Int) [net, error] -> Flushed {
  var box: outbox.Outbox = {...outbox.seal(queued), blocked: false}
  var moved = false
  for _ in range(FLUSH_SENDS) {
    let data = outbox.head(box)
    break when data.is_empty()
    match conn.send(data, timeout: 0 * 1ms) {
      Ok(_) => {
        box = outbox.advance(box, data.len(), now)
        moved = true
      }
      Err(.Timeout as failure) => {
        let sent = outbox.sent_prefix(failure.message, data.len())
        return {box: box, ok: false, moved: moved} when sent == null
        box = {...outbox.advance(box, sent, now), blocked: true}
        return {box: box, ok: true, moved: moved or sent > 0}
      }
      else => return {box: box, ok: false, moved: moved}
    }
  }

  {box: box, ok: true, moved: moved}
}

# Closes one connection and forgets its subscriptions and its queue.
proc drop_peer(live: Live, peer: broker.ConnState) [net, error] -> Live {
  let _ = peer.conn.close()
  {state: broker.remove_conn(live.state, peer.id), out: live.out.remove(peer.id)}
}

# Drops a peer that does not read fast enough, and says so on stderr. Nobody may
# be reading that, which is no reason to stop serving the others.
proc drop_slow(live: Live, peer: broker.ConnState, box: outbox.Outbox, reason: Str) -> Live {
  let _ = io.write_stderr(f"slow consumer {peer.id}: {reason}, {box.bytes} bytes and {box.frames} messages pending\n")
  let _ = io.flush_stderr()
  drop_peer(live, peer)
}

# Offers what is queued once, without waiting, then closes.
proc finish_peer(live: Live, peer: broker.ConnState, now: Int) -> Live {
  if let Ok(box) = live.out.get(peer.id) {
    let _ = flush(peer.conn, box, now)
  }

  drop_peer(live, peer)
}

# Queues bytes for one peer. A queue over its limit gets one more chance to
# move bytes to the host; if it is still over, the peer is dropped.
proc enqueue(
  live: Live,
  peer: broker.ConnState,
  data: Bytes,
  deliveries: Int,
  limits: outbox.Limits,
  now: Int,
) -> Live {
  let box = outbox.push(live.out.get(peer.id) ?? outbox.empty(), data, deliveries, now)
  return {state: live.state, out: live.out.set(peer.id, box)} unless outbox.over(box, limits)
  let flushed = flush(peer.conn, box, now)
  return drop_peer(live, peer) unless flushed.ok
  return drop_slow(live, peer, flushed.box, "pending limit exceeded") when outbox.over(flushed.box, limits)
  {state: live.state, out: live.out.set(peer.id, flushed.box)}
}

type Round = {live: Live, active: Bool}

# Flushes every queue once. Peers that refused bytes earlier in this round are
# tried again only with `again`, which also applies the stall limit.
proc flush_peers(start: Live, limits: outbox.Limits, now: Int, again: Bool) -> Round {
  return {live: start, active: false} when start.out.is_empty()
  var live = start
  var active = false
  for peer in start.state.conns {
    if let Ok(box) = live.out.get(peer.id) {
      continue when box.blocked and ! again
      let flushed = flush(peer.conn, box, now)
      if flushed.moved { active = true }
      if ! flushed.ok {
        live = drop_peer(live, peer)
      } else if flushed.box.bytes == 0 {
        live = {state: live.state, out: live.out.remove(peer.id)}
      } else if outbox.stalled(flushed.box, limits, now) {
        live = drop_slow(live, peer, flushed.box, "write deadline exceeded")
      } else {
        live = {state: live.state, out: live.out.set(peer.id, flushed.box)}
      }
    }
  }

  {live: live, active: active}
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

# Queues one published message for every selected subscription. The state's
# `delivered` counts messages queued, as nats-server counts them.
proc deliver(start: Live, subject: Str, reply_to: Str?, payload: Bytes, limits: outbox.Limits, now: Int) -> Live {
  let route = broker.select_deliveries(start.state, subject)
  var delivered = 0
  var live: Live = Live(state: route.state, out: start.out)
  for sub in route.targets {
    for peer in live.state.conns {
      if peer.id == sub.conn_id {
        let before = live.state.conns.len()
        live = enqueue(live, peer, frame.encode_msg(subject, sub.sid, reply_to, payload), 1, limits, now)
        if live.state.conns.len() == before { delivered += 1 }
        break
      }
    }
  }

  {state: {...live.state, delivered: live.state.delivered + delivered}, out: live.out}
}

pure connected(state: broker.BrokerState, conn_id: Int) -> Bool {
  for peer in state.conns {
    return true when peer.id == conn_id
  }

  false
}

# Handles every complete frame that one peer has sent so far.
proc read_frames(start: Live, peer: broker.ConnState, data: Bytes, limits: outbox.Limits, now: Int) -> Live {
  var live = start
  var rest = bytes.concat([peer.buf, data])
  loop {
    let parsed = frame.parse_frame(rest)
    return finish_peer(live, peer, now) when parsed is Err(_)
    let fr = parsed?
    break when fr == null
    let res = handle_client_frame(live.state, peer.id, fr)
    live = {state: res.state, out: live.out}
    if ! res.out.is_empty() { live = enqueue(live, peer, res.out, 0, limits, now) }
    if res.close {
      return if connected(live.state, peer.id) { finish_peer(live, peer, now) } else { live }
    }

    if fr.kind == "PUB" {
      let reply_to: Str? = if fr.tokens.len() == 4 { fr.tokens[2] } else { null }
      live = deliver(live, fr.tokens[1], reply_to, fr.payload, limits, now)
    }

    # A peer can overflow its own queue, with its own messages or with PONGs.
    return live unless connected(live.state, peer.id)
    rest = rest[fr.consumed..]
  }

  if ! rest.is_empty() or ! peer.buf.is_empty() {
    let updated: List[broker.ConnState] = collect {
      for entry in live.state.conns {
        if entry.id == peer.id { yield {...entry, buf: rest} } else { yield entry }
      }
    }
    live = {state: {...live.state, conns: updated}, out: live.out}
  }

  live
}

# Reads every live connection once and flushes what each read produced. No
# call here waits for a peer.
proc poll_conns(start: Live, limits: outbox.Limits) -> Result[Round, Error] {
  var active = false
  var live = start
  for peer in start.state.conns {
    if live.state.conns.len() != start.state.conns.len() {
      continue unless connected(live.state, peer.id)
    }

    match peer.conn.recv(65536, timeout: 0 * 1ms) {
      Ok(data) => {
        active = true
        let now = time.monotonic()?
        if data.is_empty() or peer.buf.len() + data.len() > broker.MAX_BUFFER {
          live = finish_peer(live, peer, now)
        } else {
          live = read_frames(live, peer, data, limits, now)
          live = flush_peers(live, limits, now, false).live
        }
      }
      Err(.Timeout) => {}
      else => {
        active = true
        live = drop_peer(live, peer)
      }
    }
  }

  let flushed = flush_peers(live, limits, time.monotonic()?, true)
  Ok({live: flushed.live, active: active or flushed.active})
}

## Serves NATS clients on one address for at most five minutes.
##
## `max_pending` bytes or `max_pending_messages` messages may wait for one peer
## before it is dropped. So is a peer that takes no bytes for
## `write_deadline_ms` while some are waiting.
cli main serve(
  host: Str,
  port: Int,
  max_pending = 67108864,
  max_pending_messages = 524288,
  write_deadline_ms = 10000,
) [net, time, error, io] -> Result[Int, Error] {
  guard max_pending >= frame.MAX_PAYLOAD else { fail f"--max-pending must be at least {frame.MAX_PAYLOAD}" }
  if max_pending_messages < 1 { fail "--max-pending-messages must be positive" }
  if write_deadline_ms < 1 or write_deadline_ms > 3600000 {
    fail "--write-deadline-ms must be between 1 and 3600000"
  }

  let limits = outbox.Limits(bytes: max_pending, frames: max_pending_messages, stall_ns: write_deadline_ms * 1000000)
  let listener = net.listen(host, port)?
  print "READY ${listener.port}"
  io.flush_stdout()
  let cfg: Config = Config(host:, port: listener.port, version: "0.1.0", max_payload: frame.MAX_PAYLOAD)
  var live: Live = Live(state: broker.broker_init(), out: {})
  let deadline = time.monotonic()? + 300000000000
  var running = true
  while running {
    var accepted = false
    if let Ok(conn) = listener.accept(timeout: 0 * 1ms) {
      accepted = true
      let peer = broker.ConnState(id: live.state.next_conn_id, conn:, buf: b"", connected: false)
      let state: broker.BrokerState = {
        ...live.state,
        next_conn_id: live.state.next_conn_id + 1,
        conns: live.state.conns.push(peer),
      }
      live = enqueue({state: state, out: live.out}, peer, info_frame(cfg), 0, limits, time.monotonic()?)
    }

    let round = poll_conns(live, limits)?
    live = round.live
    if time.monotonic()? >= deadline { running = false }
    if running and ! accepted and ! round.active {
      time.sleep(time.millis(broker.POLL_IDLE_MS))
    }
  }

  listener.close()
  let state = live.state
  print f"STATS published={state.published} delivered={state.delivered} pinged={state.pinged}"
  io.flush_stdout()
  Ok(0)
}
