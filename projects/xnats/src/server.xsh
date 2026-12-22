##! xnats broker entry point: INFO handshake, CONNECT, PUB/SUB, PING/PONG.
#
# Run: `xsh src/server.xsh serve 127.0.0.1 0` (port 0 picks a free port;
# the bound port is printed as `READY <port>` on stdout).
# (design notes: see projects/xnats/README.md)

use broker
use frame
use options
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

# What to do after one client frame: the new state, the bytes for this client,
# whether to close it, and its own entry, which a CONNECT changes.
type Handled = {state: broker.BrokerState, out: Bytes, close: Bool, peer: broker.ConnState}

# Refuses a frame and closes, as nats-server does. The reason is ours: for most
# of these nats-server closes without one.
pure refuse(state: broker.BrokerState, peer: broker.ConnState, reason: Str) -> Handled {
  {state: state, out: bytes.from_text(f"-ERR '{reason}'\r\n"), close: true, peer: peer}
}

pure handle_connect(state: broker.BrokerState, peer: broker.ConnState, fr: frame.Frame) -> Handled {
  return refuse(state, peer, "CONNECT needs options") when fr.tokens.len() != 2
  match options.read_connect(peer.options, fr.tokens[1]) {
    Ok(wanted) => {
      # nats-server starts afresh on a second CONNECT, but keeps what came before the first.
      {
        state: if peer.connected {
          broker.drop_subs_for(state, peer.id)
        } else {
          state
        },
        out: if wanted.verbose {
          b"+OK\r\n"
        } else {
          b""
        },
        close: false,
        peer: {...peer, connected: true, options: wanted},
      }
    }
    Err(.Refused as failure) => refuse(state, peer, failure.message)
    Err(_) => refuse(state, peer, "CONNECT options are not valid")
  }
}

pure handle_client_frame(state: broker.BrokerState, peer: broker.ConnState, fr: frame.Frame) -> Handled {
  let ok = if peer.options.verbose { b"+OK\r\n" } else { b"" }
  let count = fr.tokens.len()
  match fr.kind {
    "PING" => {state: {...state, pinged: state.pinged + 1}, out: b"PONG\r\n", close: false, peer: peer}
    "PONG" => {state: state, out: b"", close: false, peer: peer}
    "CONNECT" => handle_connect(state, peer, fr)
    "SUB" => {
      return refuse(state, peer, "SUB needs a subject, an optional queue and a sid") unless count == 3 or count == 4
      # nats-server takes any token as a sid. This broker keeps sids as numbers.
      let sid = fr.tokens[-1].parse_int_decimal() ?? 0
      return refuse(state, peer, "SUB needs a positive decimal sid") when sid <= 0
      let taken = broker.has_sub(state, peer.id, sid)
      if ! taken and ! broker.valid_filter(fr.tokens[1]) {
        return {state: state, out: b"-ERR 'Invalid Subject'\r\n", close: false, peer: peer}
      }

      let queue: Str? = if count == 4 { fr.tokens[2] } else { null }
      {state: broker.add_sub(state, peer.id, fr.tokens[1], queue, sid).state, out: ok, close: false, peer: peer}
    }
    "UNSUB" => {
      return refuse(state, peer, "UNSUB needs a sid and an optional limit") unless count == 2 or count == 3
      let sid = fr.tokens[1].parse_int_decimal() ?? 0
      let max_msgs = if count == 3 { frame.parse_size(fr.tokens[2]) } else { 0 }
      {state: broker.unsub(state, peer.id, sid, max_msgs), out: ok, close: false, peer: peer}
    }
    "PUB" => {
      return refuse(state, peer, "PUB needs a subject, an optional reply and a size") unless count == 3 or count == 4
      let bad = peer.options.pedantic and ! broker.literal_subject(fr.tokens[1])
      let warning = if bad { b"-ERR 'Invalid Publish Subject'\r\n" } else { b"" }
      {state: state, out: bytes.concat([warning, ok]), close: false, peer: peer}
    }
    else => refuse(state, peer, "Unknown Protocol Operation")
  }
}

# Queues one published message for every selected subscription. The state's
# `delivered` counts messages queued, as nats-server counts them.
proc deliver(start: Live, from: broker.ConnState, fr: frame.Frame, limits: outbox.Limits, now: Int) -> Live {
  let subject = fr.tokens[1]
  let reply_to: Str? = if fr.tokens.len() == 4 { fr.tokens[2] } else { null }
  let route = broker.select_deliveries(start.state, subject, except: if from.options.echo { 0 } else { from.id })
  var delivered = 0
  var live: Live = Live(state: route.state, out: start.out)
  for sub in route.targets {
    for peer in live.state.conns {
      if peer.id == sub.conn_id {
        let before = live.state.conns.len()
        live = enqueue(live, peer, frame.encode_msg(subject, sub.sid, reply_to, fr.payload), 1, limits, now)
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
  var me = peer
  var rest = bytes.concat([peer.buf, data])
  loop {
    let parsed = frame.parse_frame(rest)
    if parsed is Err(_) {
      if parsed is Err(.TooBig) {
        live = enqueue(live, peer, b"-ERR 'Maximum Payload Violation'\r\n", 0, limits, now)
      }

      return if connected(live.state, peer.id) { finish_peer(live, peer, now) } else { live }
    }

    let fr = parsed?
    break when fr == null
    let res = handle_client_frame(live.state, me, fr)
    me = res.peer
    live = {state: res.state, out: live.out}
    if ! res.out.is_empty() { live = enqueue(live, peer, res.out, 0, limits, now) }
    if res.close {
      return if connected(live.state, peer.id) { finish_peer(live, peer, now) } else { live }
    }

    # A peer can overflow its own queue, with its own messages or with replies.
    return live unless connected(live.state, peer.id)
    if fr.kind == "PUB" {
      live = deliver(live, me, fr, limits, now)
      return live unless connected(live.state, peer.id)
    }

    rest = rest[fr.consumed..]
  }

  if ! rest.is_empty() or ! peer.buf.is_empty() or me.options != peer.options or me.connected != peer.connected {
    let updated: List[broker.ConnState] = collect {
      for entry in live.state.conns {
        if entry.id == peer.id { yield {...me, buf: rest} } else { yield entry }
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
        if data.is_empty() {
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
      let peer = broker.ConnState(
        id: live.state.next_conn_id,
        conn:,
        buf: b"",
        connected: false,
        options: options.defaults(),
      )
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
