##! NATS broker: single-threaded poll loop over owned TcpConnections.
#
# The broker owns one TcpListener and a list of live connections. Each loop
# iteration polls the listener with `accept(timeout: 0)` and each connection
# with `recv(timeout: 0)`; a zero timeout is a non-blocking probe (Err on
# no data, Ok(empty) on peer EOF). All routing state lives in local vars of
# the broker process, so no shared mutable state or threads are needed.
# The loop runs until the deadline passes or the listener closes.

## Maximum bytes buffered for one connection before a frame completes.
export const MAX_BUFFER = 1114112

## Idle sleep between poll rounds when nothing changed.
export const POLL_IDLE_MS = 2

## One live connection: owned socket plus its partial-frame buffer.
export type ConnState = {id: Int, conn: TcpConnection, buf: Bytes, connected: Bool}

## One subscription record.
export type Sub = {conn_id: Int, sid: Int, subject: Str, queue: Str?}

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

## Subject matching with `*` (one token) and `>` (rest) wildcards.
export pure subject_matches(pattern: Str, subject: Str) -> Bool {
  let ptoks = pattern.split(".")
  let stoks = subject.split(".")
  var pi = 0
  var si = 0
  while pi < ptoks.len() {
    let p = ptoks[pi]
    return si <= stoks.len() when p == ">"
    return false when si >= stoks.len()
    return false when p != "*" and p != stoks[si]
    pi = pi + 1
    si = si + 1
  }

  si == stoks.len()
}

# Keeps only queue-group cursors that still have a live subscription.
pure prune_cursors(subs: List[Sub], cursors: Map[Int]) -> Map[Int] {
  var live: Map[Int] = {}
  for sub in subs {
    if sub.queue != null {
      let q = sub.queue
      live = live.set(q, cursors.get(q) ?? 0)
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
export pure drop_sub(state: BrokerState, conn_id: Int, sid: Int) -> BrokerState {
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

## Adds a subscription; returns the new state and the assigned sid.
export type SubResult = {state: BrokerState, sid: Int}

## Adds a subscription; returns the new state and the assigned sid.
export pure add_sub(state: BrokerState, conn_id: Int, subject: Str, queue: Str?, sid: Int) -> SubResult {
  let new_sub: Sub = Sub(conn_id:, sid:, subject:, queue:)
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

# True when a subscription belongs to `queue` and matches `subject`.
pure in_group(sub: Sub, subject: Str, queue: Str) -> Bool {
  guard sub.queue == null else {
    let q = sub.queue
    return q == queue and subject_matches(sub.subject, subject)
  }

  false
}

## Recipients selected for one published message plus the updated state.
export type RouteResult = {state: BrokerState, targets: List[Sub]}

## Selects recipients for one publication.
# Plain subscriptions fan out: every match receives a copy. Each queue group
# receives exactly one copy, selected round-robin over its matching members in
# subscription order. A group cursor advances only when that group matches and
# is taken modulo the current member count, so removal cannot strand it.
export pure select_deliveries(state: BrokerState, subject: Str) -> RouteResult {
  var targets: List[Sub] = []
  var cursors = state.queue_cursors
  var groups_seen = []
  for sub in state.subs {
    guard subject_matches(sub.subject, subject) else { continue }
    if sub.queue != null {
      let q = sub.queue
      guard q not in groups_seen else { continue }
      groups_seen += [q]
      let members = [candidate for candidate in state.subs if in_group(candidate, subject, q)]
      let cursor = cursors.get(q) ?? 0
      let pick = cursor % members.len()
      targets += [members[pick]]
      cursors = cursors.set(q, cursor + 1)
    } else {
      targets += [sub]
    }
  }

  {
    state: {
      next_conn_id: state.next_conn_id,
      subs: state.subs,
      conns: state.conns,
      published: state.published,
      delivered: state.delivered,
      pinged: state.pinged,
      queue_cursors: cursors,
    },
    targets: targets,
  }
}
