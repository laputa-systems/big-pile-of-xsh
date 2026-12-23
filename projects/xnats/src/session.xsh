##! A client that outlives its connection: reconnect with resubscription, a
##! bounded buffer for what is published meanwhile, requests with a timeout, and
##! drain. The rules and the defaults are those of nats.go.
#
# XSH has no background tasks, so a session works only inside its calls. The
# calls that wait also reconnect; those that send only notice that the connection
# is gone and then keep what they were given. Every call returns the session to go
# on with. An older value must not be used again, because its unread bytes are old.

use client
use frame
use headers

## Most bytes of messages kept for later while a call waits for something else.
## The line that each came with counts as well.
export const MAX_KEPT = 67108864

# Most bytes read ahead by one call that does not wait, and most that such calls
# add to `kept`.
const MAX_AHEAD = 1048576

# For the connection, and again for all of the handshake.
# `kept` collects small messages in its last block up to the first size, and
# joins blocks up to the second.
const SMALL_BLOCK = 16384
const LARGE_BLOCK = 4194304

const CONNECT_TIMEOUT_MS = 2000
const SEND_TIMEOUT_MS = 5000

## How a session reconnects. `max_reconnects` attempts may fail in a row, each
## after `wait_ms`. At `buffer` bytes of pending messages the next is refused.
export type Rules = {wait_ms: Int = 2000, max_reconnects: Int = 60, buffer: Int = 8388608}

## One subscription. After `limit` messages, if it is not 0, it ends.
export type Subscription = {sid: Int, subject: Str, queue: Str?, delivered: Int, limit: Int}

## One received message.
export type Message = {sid: Int, subject: Str, reply_to: Str?, header: Bytes, payload: Bytes}

## Where a session is in its life.
export enum Phase { Connected, Reconnecting, Draining, Closed }

## One session. `reconnects` counts successful ones and `attempts` the failures
## since then. `kept` holds the frames of `kept_count` messages in order, joined
## to a few blocks, because a change to a record costs time for every item of its
## lists. `dropped` counts messages that did not fit in `kept`, and `pings`
## those that this connection has not answered. `breaks` counts the times that
## something already sent may have been lost. A request waits for `answer` on
## the subject `awaited`. `last_error` is the last -ERR of the server.
export type Session = {
  host: Str,
  port: Int,
  rules: Rules,
  status: Phase,
  link: client.Client,
  subs: List[Subscription],
  next_sid: Int,
  kept: List[Bytes],
  kept_count: Int,
  kept_bytes: Int,
  dropped: Int,
  pending: List[Bytes],
  pending_bytes: Int,
  reconnects: Int,
  attempts: Int,
  breaks: Int,
  retry_at: Int,
  pings: Int,
  inbox: Str,
  inbox_sid: Int,
  requests: Int,
  awaited: Str,
  answer: Message?,
  last_error: Str,
}

proc now_ms() -> Result[Int, Error] {
  Ok(time.monotonic()? / 1000000)
}

## Connects for the first time. That fails at once when nobody answers.
export proc open(host: Str, port: Int, rules: Rules) [net, env, time, error] -> Result[Session, Error] {
  if rules.wait_ms < 0 or rules.max_reconnects < 0 or rules.buffer < 0 { fail "a reconnect rule is negative" }
  let link = client.handshake(host, port, CONNECT_TIMEOUT_MS)?
  Ok(
    Session(
      host:,
      port:,
      rules:,
      status: .Connected,
      link:,
      subs: [],
      next_sid: 1,
      kept: [],
      kept_count: 0,
      kept_bytes: 0,
      dropped: 0,
      pending: [],
      pending_bytes: 0,
      reconnects: 0,
      attempts: 0,
      breaks: 0,
      retry_at: 0,
      pings: 0,
      inbox: f"_INBOX.{random.secure_bytes(16)?.hex()}",
      inbox_sid: 0,
      requests: 0,
      awaited: "",
      answer: null,
      last_error: "",
    ),
  )
}

# The connection is gone. What was read in full stays, half a frame does not.
proc lost(session: Session) -> Result[Session, Error] {
  let _ = session.link.conn.close()
  # A drain ends with its connection, because its subscriptions are gone.
  return Ok({...session, status: .Closed, breaks: session.breaks + 1}) when session.status is .Draining
  Ok(
    {
      ...session,
      status: .Reconnecting,
      link: {...session.link, buf: b""},
      attempts: 0,
      breaks: session.breaks + 1,
      retry_at: now_ms()? + session.rules.wait_ms,
      pings: 0,
    },
  )
}

pure subscribe_line(sub: Subscription) -> Str {
  if sub.queue == null { f"SUB {sub.subject} {sub.sid}\r\n" } else { f"SUB {sub.subject} {sub.queue} {sub.sid}\r\n" }
}

# Everything the new connection has to be told, in the order of nats.go.
pure renewal(session: Session) -> Bytes {
  var lines = ""
  for sub in session.subs {
    lines += subscribe_line(sub)
    if sub.limit > 0 { lines += f"UNSUB {sub.sid} {sub.limit - sub.delivered}\r\n" }
  }

  bytes.concat([bytes.from_text(lines), @session.pending])
}

# Makes the next attempt to reconnect when it is due.
proc revive(session: Session) -> Result[Session, Error] {
  return Ok(session) unless session.status is .Reconnecting
  return Ok(session) when now_ms()? < session.retry_at
  if session.attempts >= session.rules.max_reconnects {
    return Ok({...session, status: .Closed, pending: [], pending_bytes: 0})
  }

  if let Ok(link) = client.handshake(session.host, session.port, CONNECT_TIMEOUT_MS) {
    # As in nats.go the buffer is given up once sending begins. The server may
    # have had any part of it, so the next connection would get messages twice.
    let sending = {...session, link: link, pending: [], pending_bytes: 0, attempts: 0}
    if let Ok(_) = link.conn.send(renewal(session), timeout: time.millis(SEND_TIMEOUT_MS)) {
      return Ok({...sending, status: .Connected, reconnects: session.reconnects + 1})
    }

    return lost(sending)
  }

  let attempts = session.attempts + 1
  if attempts >= session.rules.max_reconnects {
    return Ok({...session, status: .Closed, attempts: attempts, pending: [], pending_bytes: 0})
  }

  Ok({...session, attempts: attempts, retry_at: now_ms()? + session.rules.wait_ms})
}

pure message_of(message: frame.Frame) -> Message {
  let plain = if message.kind == "HMSG" { 5 } else { 4 }
  Message(
    sid: message.tokens[2].parse_int_decimal() ?? 0,
    subject: message.tokens[1],
    reply_to: if message.tokens.len() > plain {
      message.tokens[3]
    } else {
      null
    },
    header: message.header,
    payload: message.payload,
  )
}

# Appends one frame. A full last block is joined with those before it that are
# not much larger, so sizes at least halve from one block to the next.
pure keep(kept: List[Bytes], raw: Bytes) -> List[Bytes] {
  return [raw] when kept.is_empty()
  var count = kept.len() - 1
  var last = kept[count]
  return kept[..count] + [bytes.concat([last, raw])] when last.len() + raw.len() <= SMALL_BLOCK
  while count > 0 and kept[count - 1].len() < 2 * last.len() and kept[count - 1].len() + last.len() <= LARGE_BLOCK {
    last = bytes.concat([kept[count - 1], last])
    count -= 1
  }

  kept[..count] + [last, raw]
}

# Counts one message for its subscription. Messages for a subscription that
# ended are dropped.
pure received(session: Session, message: frame.Frame, raw: Bytes) -> Session {
  let sid = message.tokens[2].parse_int_decimal() ?? 0
  var known = false
  let subs: List[Subscription] = collect {
    for sub in session.subs {
      guard sub.sid == sid else {
        yield sub
        continue
      }

      known = true
      let count = sub.delivered + 1
      yield {...sub, delivered: count} when sub.limit == 0 or count < sub.limit
    }
  }
  return session unless known
  if sid == session.inbox_sid {
    # Anything else for the inbox answers a request that has ended.
    return session unless message.tokens[1] == session.awaited
    return {...session, awaited: "", answer: message_of(message)}
  }

  return {...session, subs: subs, dropped: session.dropped + 1} when session.kept_bytes + raw.len() > MAX_KEPT
  {
    ...session,
    subs: subs,
    kept: keep(session.kept, raw),
    kept_count: session.kept_count + 1,
    kept_bytes: session.kept_bytes + raw.len(),
  }
}

# Handles every complete frame that was read.
proc read_frames(start: Session) -> Result[Session, Error] {
  var session = start
  loop {
    guard let parsed = frame.parse_frame(session.link.buf, max_payload: client.MAX_DELIVERY) else {
      return lost(session)
    }
    guard parsed != null else { return Ok(session) }
    let raw = session.link.buf[..parsed.consumed]
    session = {...session, link: {...session.link, buf: session.link.buf[parsed.consumed..]}}
    match parsed.kind {
      "MSG" | "HMSG" => session = received(session, parsed, raw)
      "PONG" => session = {...session, pings: if session.pings > 0 { session.pings - 1 } else { 0 }}
      "PING" => {
        if session.link.conn.send(b"PONG\r\n", timeout: time.millis(SEND_TIMEOUT_MS)) is Err(_) {
          return lost(session)
        }
      }
      # After most of these the server closes, which the next read finds.
      "-ERR" => session = {...session, last_error: parsed.tokens[1..].join(" ")}
      # What the server takes can change while it runs.
      "INFO" => session = {...session, link: client.informed(session.link, parsed.tokens[1..].join("")) ?? session.link}
      else => {}
    }
  }
}

# Takes what one `recv` gave.
proc arrived(session: Session, data: Bytes) -> Result[Session, Error] {
  return lost(session) when data.is_empty()
  read_frames({...session, link.buf: bytes.concat([session.link.buf, data])})
}

# Waits up to `wait_ms` for bytes or for the time to reconnect.
proc turn(start: Session, wait_ms: Int) -> Result[Session, Error] {
  return Ok(start) when start.status is .Closed
  if start.status is .Reconnecting {
    let left = start.retry_at - now_ms()?
    if left > 0 { time.sleep(time.millis(if left < wait_ms { left } else { wait_ms })) }
    return read_frames(revive(start)?)
  }

  match start.link.conn.recv(65536, timeout: time.millis(wait_ms)) {
    Ok(data) => arrived(start, data)
    Err(.Timeout) => Ok(start)
    else => lost(start)
  }
}

# A call that sends looks for the end of the connection first, because a send
# to a peer that is gone succeeds once and its bytes are lost. The end comes
# behind everything unread, of which one call reads MAX_AHEAD bytes.
proc look(start: Session) -> Result[Session, Error] {
  var session = start
  var ahead = 0
  while ahead < MAX_AHEAD and session.kept_bytes < MAX_AHEAD {
    break when session.status is .Closed or session.status is .Reconnecting
    match session.link.conn.recv(65536, timeout: 0ms) {
      Ok(data) => {
        ahead += data.len()
        session = arrived(session, data)?
      }
      Err(.Timeout) => break
      else => session = lost(session)?
    }
  }

  Ok(session)
}

# Sends one whole message, or keeps it for the next connection.
proc put(session: Session, data: Bytes) -> Result[Session, Error] {
  # Only a drain that has just ended gets here closed. Failing would lose what it read.
  return Ok(session) when session.status is .Closed
  guard session.status is .Reconnecting else {
    if session.link.conn.send(data, timeout: time.millis(SEND_TIMEOUT_MS)) is Ok(_) { return Ok(session) }
    # The server got part of it at most, which is no message.
    let after = lost(session)?
    return Ok(after) unless after.status is .Reconnecting
    return Ok({...after, pending: [data], pending_bytes: data.len()})
  }

  Ok({...session, pending: [@session.pending, data], pending_bytes: session.pending_bytes + data.len()})
}

# nats.go looks for spaces when it publishes and leaves the rest to the server.
pure no_space(subject: Str) -> Bool {
  ! (subject.is_empty() or " " in subject or "\t" in subject or "\r" in subject or "\n" in subject)
}

pure filter(subject: Str) -> Bool {
  no_space(subject) and ! (subject.starts_with(".") or subject.ends_with(".") or ".." in subject)
}

## Subscribes, for one member of a queue group when `queue` is given. The new
## subscription is the last of `subs`.
export proc subscribe(before: Session, subject: Str, queue: Str? = null) [net, time, error] -> Result[Session, Error] {
  if before.status is .Draining { fail "connection draining" }
  fail "invalid subject" unless filter(subject) and (queue == null or no_space(queue))
  if before.status is .Closed { fail "connection closed" }
  let session = look(before)?
  let sub = Subscription(sid: session.next_sid, subject:, queue:, delivered: 0, limit: 0)
  let changed = {...session, subs: session.subs + [sub], next_sid: session.next_sid + 1}
  # A reconnect sends every subscription, so this one must not wait there too.
  return Ok(changed) when session.status is .Reconnecting
  match changed.link.conn.send(bytes.from_text(subscribe_line(sub)), timeout: time.millis(SEND_TIMEOUT_MS)) {
    Ok(_) => Ok(changed)
    Err(_) => lost(changed)
  }
}

## Ends a subscription, at once or when it has had `limit` messages in all.
export proc unsubscribe(before: Session, sid: Int, limit = 0) [net, time, error] -> Result[Session, Error] {
  fail "invalid subscription" when [sub for sub in before.subs if sub.sid == sid].is_empty()
  if before.status is .Closed { fail "connection closed" }
  let session = look(before)?
  return Ok(session) when session.status is .Closed
  let subs: List[Subscription] = collect {
    for sub in session.subs {
      guard sub.sid == sid else {
        yield sub
        continue
      }

      yield {...sub, limit: limit} when limit > sub.delivered
    }
  }
  let changed = {...session, subs: subs}
  return Ok(changed) when session.status is .Reconnecting
  let line = if limit > 0 { f"UNSUB {sid} {limit}\r\n" } else { f"UNSUB {sid}\r\n" }
  match changed.link.conn.send(bytes.from_text(line), timeout: time.millis(SEND_TIMEOUT_MS)) {
    Ok(_) => Ok(changed)
    Err(_) => lost(changed)
  }
}

# Writes one message, or says why the session refuses it. Nothing has been read
# or sent then, so a caller that fails here loses nothing. The order of the
# reasons is that of nats.go.
proc written(
  session: Session,
  subject: Str,
  payload: Bytes,
  reply_to: Str?,
  fields: List[headers.Field],
) -> Result[Bytes, Error] {
  let header = headers.encode(fields)?
  fail "invalid subject" unless no_space(subject) and (reply_to == null or no_space(reply_to))
  fail "headers not supported by this server" when ! header.is_empty() and ! session.link.headers
  if session.status is .Closed { fail "connection closed" }
  fail "maximum payload exceeded" when header.len() + payload.len() > session.link.max_payload
  if session.status is .Reconnecting and session.pending_bytes >= session.rules.buffer {
    fail "outbound buffer limit exceeded"
  }

  Ok(
    if header.is_empty() {
      frame.encode_pub(subject, reply_to, payload)
    } else {
      frame.encode_hpub(subject, reply_to, header, payload)
    },
  )
}

## Publishes one message. Without a connection it waits in the buffer, and a
## buffer that is full refuses it: the session before the call is then still the
## one to go on with.
export proc publish(
  before: Session,
  subject: Str,
  payload: Bytes,
  reply_to: Str? = null,
  fields: List[headers.Field] = [],
) [net, time, error] -> Result[Session, Error] {
  let data = written(before, subject, payload, reply_to, fields)?
  put(look(before)?, data)
}

## What waiting for a message gave. `message` is null when the time ran out or
## the session is closed.
export type Next = {session: Session, message: Message?}

# Takes the first message that was kept.
proc take(session: Session) -> Result[Next, Error] {
  let first = session.kept[0]
  guard let parsed = frame.parse_frame(first, max_payload: client.MAX_DELIVERY) else {
    fail "a kept message is damaged"
  }
  guard parsed != null else { fail "a kept message is cut" }
  let left: List[Bytes] = if parsed.consumed < first.len() { [first[parsed.consumed..]] } else { [] }
  Ok(
    {
      session: {
        ...session,
        kept: left + session.kept[1..],
        kept_count: session.kept_count - 1,
        kept_bytes: session.kept_bytes - parsed.consumed,
      },
      message: message_of(parsed),
    },
  )
}

## Waits for the next message of any subscription, reconnecting if need be.
export proc next_message(before: Session, timeout_ms: Int) [net, time, error] -> Result[Next, Error] {
  let deadline = now_ms()? + timeout_ms
  var session = before
  loop {
    guard session.kept.is_empty() else { return take(session) }
    let left = deadline - now_ms()?
    return Ok({session: session, message: null}) when left < 0 or session.status is .Closed
    session = turn(session, left)?
  }
}

## Whether the server has handled everything sent on this connection.
export type Flushed = {session: Session, ok: Bool}

## Sends PING and waits for its PONG. Without a connection it first waits for the
## next one, which gets what was published meanwhile. When the connection ends
## after that, `ok` is false at once, because what was sent may be lost.
export proc flush(before: Session, timeout_ms: Int) [net, time, error] -> Result[Flushed, Error] {
  let deadline = now_ms()? + timeout_ms
  var session = before
  var asked = false
  loop {
    return Ok({session: session, ok: false}) when session.status is .Closed or session.breaks != before.breaks
    if ! (session.status is .Reconnecting) and ! asked {
      asked = true
      if session.link.conn.send(b"PING\r\n", timeout: time.millis(SEND_TIMEOUT_MS)) is Err(_) {
        session = lost(session)?
        continue
      }

      session = {...session, pings: session.pings + 1}
    }

    let left = deadline - now_ms()?
    return Ok({session: session, ok: false}) when left < 0
    session = turn(session, left)?
    return Ok({session: session, ok: true}) when asked and session.pings == 0 and session.breaks == before.breaks
  }
}

## How a request ended.
export enum Reply { Answered(Message), NobodyThere, TimedOut, Ended }

## What a request gave.
export type Answer = {session: Session, reply: Reply}

## Publishes a request and waits for one answer. Messages of subscriptions that
## come meanwhile are kept for `next_message`. A late or second answer is dropped.
## A request is not repeated after a reconnect, so it may then run out of time.
export proc request(
  before: Session,
  subject: Str,
  payload: Bytes,
  timeout_ms: Int,
  fields: List[headers.Field] = [],
) [net, time, error] -> Result[Answer, Error] {
  let deadline = now_ms()? + timeout_ms
  let number = before.requests + 1
  let reply_to = f"{before.inbox}.{number}"
  # A refusal has to come before the first request subscribes.
  let data = written(before, subject, payload, reply_to, fields)?
  var session = before
  if session.inbox_sid == 0 {
    session = subscribe(session, f"{session.inbox}.*")?
    session = {...session, inbox_sid: session.next_sid - 1}
  }

  session = put({...look(session)?, requests: number, awaited: reply_to, answer: null}, data)?
  loop {
    let message = session.answer
    if message != null {
      session = {...session, answer: null}
      return Ok({session: session, reply: .NobodyThere}) when frame.no_responders(message.header, message.payload)
      return Ok({session: session, reply: .Answered(message)})
    }

    let left = deadline - now_ms()?
    if session.status is .Closed or left < 0 {
      let reply: Reply = if session.status is .Closed { .Ended } else { .TimedOut }
      return Ok({session: {...session, awaited: ""}, reply: reply})
    }

    session = turn(session, left)?
  }
}

## Ends every subscription and waits until no more messages can come. Those that
## came are still there for `next_message`, and what they call for may be
## published until `close`. A drain that ran out of time may be asked for again,
## and waits for the rest. A call that finds the connection gone gives a closed
## session, with what had come. Without a connection there is nothing to drain and the
## session closes.
export proc drain(before: Session, timeout_ms: Int) [net, time, error] -> Result[Flushed, Error] {
  if before.status is .Closed { fail "connection closed" }
  return ended(before, timeout_ms) when before.status is .Draining
  let session = look(before)?
  if session.status is .Reconnecting { return Ok({session: {...session, status: .Closed}, ok: false}) }
  let lines = [f"UNSUB {sub.sid}\r\n" for sub in session.subs]
  let draining: Session = {...session, status: .Draining}
  if session.link.conn.send(bytes.from_text(lines.join("")), timeout: time.millis(SEND_TIMEOUT_MS)) is Err(_) {
    return Ok({session: lost(draining)?, ok: false})
  }

  ended(draining, timeout_ms)
}

# Waits until the server has read the UNSUBs. Until then messages may come, so
# their subscriptions stay.
proc ended(session: Session, timeout_ms: Int) -> Result[Flushed, Error] {
  let done = flush(session, timeout_ms)?
  Ok({session: if done.ok { {...done.session, subs: []} } else { done.session }, ok: done.ok})
}

## Sends what is left and closes. `ok` says whether the server has it all.
export proc close(before: Session, timeout_ms: Int) [net, time, error] -> Result[Flushed, Error] {
  return Ok({session: before, ok: false}) when before.status is .Closed
  if before.status is .Reconnecting {
    return Ok({session: {...before, status: .Closed}, ok: false})
  }

  let done = flush(before, timeout_ms)?
  let _ = done.session.link.conn.close()
  Ok({session: {...done.session, status: .Closed}, ok: done.ok})
}
