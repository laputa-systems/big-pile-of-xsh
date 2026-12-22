##! Route COUNT published messages through the broker's state without a socket.
use broker
use frame

pure subscribed() -> broker.BrokerState {
  var state = broker.broker_init()
  state = broker.add_sub(state, 1, "orders.*.new", null, 11).state
  state = broker.add_sub(state, 2, "orders.>", "workers", 21).state
  state = broker.add_sub(state, 3, "orders.>", "workers", 31).state
  state = broker.add_sub(state, 4, "orders.3.new", null, 41).state
  state = broker.add_sub(state, 5, "invoices.>", null, 51).state
  state
}

cli main(count: Int) [error] {
  let published = bytes.concat(
    [
      frame.encode_pub(f"orders.{i % 7}.{if i % 5 == 4 { "done" } else { "new" }}", null, bytes.from_text(f"order {i}"))
      for i in range(count)
    ],
  )
  var state = subscribed()
  var at = 0
  while at < published.len() {
    guard let parsed = frame.parse_frame(published[at..]) else { fail "bad frame" }
    guard let message = parsed else { fail "short frame" }
    at += message.consumed
    let route = broker.select_deliveries(state, message.tokens[1])
    state = route.state
    for sub in route.targets {
      let sent = frame.encode_msg(message.tokens[1], sub.sid, null, message.payload)
      print f"{sub.conn_id} {sent.hex()}"
    }
  }
}
