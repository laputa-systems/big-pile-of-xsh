##! Client demo entry point: connect, ping, subscribe, publish, read one message.
use client as client

## Connects, pings, subscribes to `demo`, publishes, and reads one message.
cli main demo(host: Str, port: Int) [net, error, io] -> Result[Int, Error] {
  let c0 = client.connect(host, port)?
  let c1 = client.ping(c0)?
  print "PING ok"
  io.flush_stdout()?
  let sub = client.subscribe(c1, "demo", null)
  let c2 = client.publish(sub.client, "demo", null, bytes.from_text("hello"))?
  let got = client.next_msg(c2)?
  print "MSG received"
  io.flush_stdout()?
  let _ = client.close(got.client)?
  Ok(0)
}
