##! NATS broker: single-threaded poll loop over owned TcpConnections.
#
# The broker owns one TcpListener and a list of live connections. Each loop
# iteration polls the listener with `accept(timeout: 0)` and each connection
# with `recv(timeout: 0)`; a zero timeout is a non-blocking probe (Err on
# no data, Ok(empty) on peer EOF). All routing state lives in local vars of
# the broker process, so no shared mutable state or threads are needed.
# The loop runs until the deadline passes or the listener closes.

use options

## Idle sleep between poll rounds when nothing changed.
export const POLL_IDLE_MS = 2

## One live connection: owned socket, the start of a frame that is not complete
## yet, whether it has sent CONNECT, and what that asked for. `info` is the
## second INFO, which follows the first PONG after CONNECT, or empty after that.
export type ConnState = {
  id: Int,
  conn: TcpConnection,
  buf: Bytes,
  connected: Bool,
  options: options.Options,
  info: Bytes = b"",
}

## One subscription record. The client chose `sid`, which may be any token. `delivered` counts deliveries so far and
## `max_msgs` is an absolute delivery limit (0 means unlimited).
export type Sub = {
  conn_id: Int,
  sid: Str,
  subject: Str,
  queue: Str?,
  delivered: Int,
  max_msgs: Int,
}

## Broker routing state (local to the broker process).
export type BrokerState = {
  next_conn_id: Int,
  subs: List[Sub],
  conns: List[ConnState],
  published: Int,
  delivered: Int,
  pinged: Int,
  queue_cursors: Map[Int],
}

## Creates the empty broker state.
export pure broker_init() -> BrokerState {
  {next_conn_id: 1, subs: [], conns: [], published: 0, delivered: 0, pinged: 0, queue_cursors: {}}
}

pure has_empty_token(subject: Str) -> Bool {
  subject.is_empty() or subject.starts_with(".") or subject.ends_with(".") or ".." in subject
}

## Whether SUB may use this subject: no empty token, and `>` only at the end.
export pure valid_filter(subject: Str) -> Bool {
  return false when has_empty_token(subject)
  return true unless ">" in subject
  let tokens = subject.split(".")
  for item in tokens |> enumerate() {
    return false when item.value == ">" and item.index < tokens.len() - 1
  }

  true
}

## Whether a subject names one destination: no empty token and no wildcard.
export pure literal_subject(subject: Str) -> Bool {
  return false when has_empty_token(subject)
  return true unless "*" in subject or ">" in subject
  for token in subject.split(".") {
    return false when token == "*" or token == ">"
  }

  true
}

## Subject matching with `*` (one token) and `>` (rest) wildcards.
export pure subject_matches(pattern: Str, subject: Str) -> Bool {
  let ptoks = pattern.split(".")
  let stoks = subject.split(".")
  var pi = 0
  var si = 0
  while pi < ptoks.len() {
    let p = ptoks[pi]
    return si < stoks.len() and pi == ptoks.len() - 1 when p == ">"
    return false when si >= stoks.len()
    return false when p != "*" and p != stoks[si]
    pi = pi + 1
    si = si + 1
  }

  si == stoks.len()
}

pure subscription_key(sub: Sub) -> Str {
  f"{sub.conn_id}/{sub.sid}"
}

pure prune_cursors(subs: List[Sub], cursors: Map[Int]) -> Map[Int] {
  var live: Map[Int] = {}
  for sub in subs {
    if sub.queue != null {
      let key = subscription_key(sub)
      if let Ok(turn) = cursors.get(key) { live = live.set(key, turn) }
    }
  }

  live
}

## Removes all subscriptions belonging to a connection.
export pure drop_subs_for(state: BrokerState, conn_id: Int) -> BrokerState {
  var subs: List[Sub] = [s for s in state.subs if s.conn_id != conn_id]
  {
    next_conn_id: state.next_conn_id,
    subs: subs,
    conns: state.conns,
    published: state.published,
    delivered: state.delivered,
    pinged: state.pinged,
    queue_cursors: prune_cursors(subs, state.queue_cursors),
  }
}

## Removes one subscription by sid on one connection.
export pure drop_sub(state: BrokerState, conn_id: Int, sid: Str) -> BrokerState {
  var subs: List[Sub] = [s for s in state.subs if s.conn_id != conn_id or s.sid != sid]
  {
    next_conn_id: state.next_conn_id,
    subs: subs,
    conns: state.conns,
    published: state.published,
    delivered: state.delivered,
    pinged: state.pinged,
    queue_cursors: prune_cursors(subs, state.queue_cursors),
  }
}

## Whether a connection has a subscription with this sid.
export pure has_sub(state: BrokerState, conn_id: Int, sid: Str) -> Bool {
  for sub in state.subs {
    return true when sub.conn_id == conn_id and sub.sid == sid
  }

  false
}

## Adds a subscription; returns the new state and the assigned sid.
export type SubResult = {state: BrokerState, sid: Str}

## Adds a subscription; returns the new state and the assigned sid.
export pure add_sub(state: BrokerState, conn_id: Int, subject: Str, queue: Str?, sid: Str) -> SubResult {
  for sub in state.subs {
    return {state: state, sid: sid} when sub.conn_id == conn_id and sub.sid == sid
  }

  let new_sub: Sub = Sub(conn_id:, sid:, subject:, queue:, delivered: 0, max_msgs: 0)
  {
    state: {
      next_conn_id: state.next_conn_id,
      subs: state.subs.push(new_sub),
      conns: state.conns,
      published: state.published,
      delivered: state.delivered,
      pinged: state.pinged,
      queue_cursors: state.queue_cursors,
    },
    sid: sid,
  }
}

## Applies `UNSUB sid [max_msgs]` for one connection. A positive `max_msgs`
## greater than the subscription's delivered count sets an absolute delivery
## limit; otherwise the subscription is removed immediately. Repeated requests
## replace the limit, and unknown subscriptions are ignored.
export pure unsub(state: BrokerState, conn_id: Int, sid: Str, max_msgs: Int) -> BrokerState {
  var found = false
  var delivered = 0
  for sub in state.subs {
    if sub.conn_id == conn_id and sub.sid == sid {
      found = true
      delivered = sub.delivered
    }
  }

  return state unless found
  return drop_sub(state, conn_id, sid) unless max_msgs > 0 and max_msgs > delivered
  let updated: List[Sub] = collect {
    for sub in state.subs {
      if sub.conn_id == conn_id and sub.sid == sid {
        yield Sub(
          conn_id: sub.conn_id,
          sid: sub.sid,
          subject: sub.subject,
          queue: sub.queue,
          delivered: sub.delivered,
          max_msgs:,
        )
      } else {
        yield sub
      }
    }
  }
  {
    next_conn_id: state.next_conn_id,
    subs: updated,
    conns: state.conns,
    published: state.published,
    delivered: state.delivered,
    pinged: state.pinged,
    queue_cursors: state.queue_cursors,
  }
}

## Removes a connection from the state and drops its subscriptions.
export pure remove_conn(state: BrokerState, conn_id: Int) -> BrokerState {
  let dropped = drop_subs_for(state, conn_id)
  var conns: List[ConnState] = [c for c in state.conns if c.id != conn_id]
  {
    next_conn_id: state.next_conn_id,
    subs: dropped.subs,
    conns: conns,
    published: state.published,
    delivered: state.delivered,
    pinged: state.pinged,
    queue_cursors: dropped.queue_cursors,
  }
}

## The sid under which a connection itself hears `subject` outside any queue
## group, or null. That is where it learns that nobody answers its request.
export pure sid_for(state: BrokerState, conn_id: Int, subject: Str) -> Str? {
  return null when has_empty_token(subject)
  for sub in state.subs {
    return sub.sid when sub.conn_id == conn_id and sub.queue == null and subject_matches(sub.subject, subject)
  }

  null
}

## Recipients selected for one published message plus the updated state.
export type RouteResult = {state: BrokerState, targets: List[Sub]}

## Each queue picks the least recently selected matching subscription.
## Ties follow subscription order. Plain subscribers receive every match.
## Every selected subscription counts one delivery; a subscription that
## reaches its absolute limit is still included in this route and then removed.
## A subject with an empty token reaches nobody. Subscriptions of connection
## `except` are passed over; that is a publisher that asked for no echo.
export pure select_deliveries(state: BrokerState, subject: Str, except = 0) -> RouteResult {
  var targets: List[Sub] = []
  var slots: Map[Int] = {}
  var cursors = state.queue_cursors
  let nowhere = has_empty_token(subject)
  for sub in state.subs {
    break when nowhere
    continue when sub.conn_id == except
    continue when sub.max_msgs > 0 and sub.delivered >= sub.max_msgs
    guard subject_matches(sub.subject, subject) else { continue }
    if sub.queue != null {
      let q = sub.queue
      if let Ok(slot) = slots.get(q) {
        let best = cursors.get(subscription_key(targets[slot])) ?? 0
        let turn = cursors.get(subscription_key(sub)) ?? 0
        if turn < best { targets[slot] = sub }
        continue
      }

      slots = slots.set(q, targets.len())
    }

    targets += [sub]
  }

  let published = state.published + 1
  for sub in targets {
    if sub.queue != null {
      cursors = cursors.set(subscription_key(sub), published)
    }
  }

  var deliveries: Map[Int] = {}
  for sub in targets {
    let key = subscription_key(sub)
    deliveries = deliveries.set(key, (deliveries.get(key) ?? 0) + 1)
  }

  let live_subs: List[Sub] = collect {
    for sub in state.subs {
      let count = deliveries.get(subscription_key(sub)) ?? 0
      let delivered = sub.delivered + count
      continue when sub.max_msgs > 0 and delivered >= sub.max_msgs
      yield Sub(
        conn_id: sub.conn_id,
        sid: sub.sid,
        subject: sub.subject,
        queue: sub.queue,
        delivered:,
        max_msgs: sub.max_msgs,
      )
    }
  }

  {
    state: {
      next_conn_id: state.next_conn_id,
      subs: live_subs,
      conns: state.conns,
      published: published,
      delivered: state.delivered,
      pinged: state.pinged,
      queue_cursors: prune_cursors(live_subs, cursors),
    },
    targets: targets,
  }
}
