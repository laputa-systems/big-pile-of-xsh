##! Client demo entry point: connect, ping, subscribe, publish, read one message.
use client

## Connects, pings, subscribes to `demo`, publishes, and reads one message.
cli main demo(host: Str, port: Int) [net, time, error, io] -> Result[Int, Error] {
  let c0 = client.connect(host, port)?
  let c1 = client.ping(c0)?
  print "PING ok"
  io.flush_stdout()
  let sub = client.subscribe(c1, "demo", null)
  let c2 = client.publish(sub.client, "demo", null, bytes.from_text("hello"))?
  let got = client.next_msg(c2)?
  if got.frame.tokens.len() < 2 or got.frame.tokens[1] != "demo" {
    fail "unexpected subject"
  }

  if got.frame.payload != bytes.from_text("hello") {
    fail "unexpected payload"
  }

  print "MSG received"
  io.flush_stdout()
  let _ = client.close(got.client)?
  Ok(0)
}
