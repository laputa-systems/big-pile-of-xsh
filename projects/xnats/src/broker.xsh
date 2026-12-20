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
}

## Creates the empty broker state.
export pure broker_init() -> BrokerState {
  {next_conn_id: 1, subs: [], conns: [], published: 0, delivered: 0, pinged: 0}
}

## Subject matching with `*` (one token) and `>` (rest) wildcards.
export pure subject_matches(pattern: Str, subject: Str) -> Bool {
  let ptoks = pattern.split(".")
  let stoks = subject.split(".")
  var pi = 0
  var si = 0
  while pi < ptoks.len() {
    let p = ptoks[pi]
    if p == ">" { return si <= stoks.len() }
    if si >= stoks.len() { return false }
    if p != "*" and p != stoks[si] { return false }
    pi = pi + 1
    si = si + 1
  }

  si == stoks.len()
}

## Removes all subscriptions belonging to a connection.
export pure drop_subs_for(state: BrokerState, conn_id: Int) -> BrokerState {
  var subs: List[Sub] = []
  for s in state.subs {
    if s.conn_id != conn_id { subs = subs.push(s) }
  }

  {
    next_conn_id: state.next_conn_id,
    subs: subs,
    conns: state.conns,
    published: state.published,
    delivered: state.delivered,
    pinged: state.pinged,
  }
}

## Removes one subscription by sid on one connection.
export pure drop_sub(state: BrokerState, conn_id: Int, sid: Int) -> BrokerState {
  var subs: List[Sub] = []
  for s in state.subs {
    if s.conn_id != conn_id or s.sid != sid { subs = subs.push(s) }
  }

  {
    next_conn_id: state.next_conn_id,
    subs: subs,
    conns: state.conns,
    published: state.published,
    delivered: state.delivered,
    pinged: state.pinged,
  }
}

## Adds a subscription; returns the new state and the assigned sid.
export type SubResult = {state: BrokerState, sid: Int}

## Adds a subscription; returns the new state and the assigned sid.
export pure add_sub(state: BrokerState, conn_id: Int, subject: Str, queue: Str?) -> SubResult {
  let sid = state.subs.len() + 1
  let new_sub: Sub = {conn_id: conn_id, sid: sid, subject: subject, queue: queue}
  {
    state: {
      next_conn_id: state.next_conn_id,
      subs: state.subs.push(new_sub),
      conns: state.conns,
      published: state.published,
      delivered: state.delivered,
      pinged: state.pinged,
    },
    sid: sid,
  }
}

## Removes a connection from the state and drops its subscriptions.
export pure remove_conn(state: BrokerState, conn_id: Int) -> BrokerState {
  var subs: List[Sub] = []
  for s in state.subs {
    if s.conn_id != conn_id { subs = subs.push(s) }
  }

  var conns: List[ConnState] = []
  for c in state.conns {
    if c.id != conn_id { conns = conns.push(c) }
  }

  {
    next_conn_id: state.next_conn_id,
    subs: subs,
    conns: conns,
    published: state.published,
    delivered: state.delivered,
    pinged: state.pinged,
  }
}
