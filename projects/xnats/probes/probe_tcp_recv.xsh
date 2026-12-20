##! Probe: TcpConnection.recv timeout semantics.
##
## recv(timeout: 0) on an idle connection returns Err (Timeout) rather than
## Ok(empty); Ok(empty) means the peer finished sending (EOF). This is what
## makes a single-threaded poll loop over TcpConnections possible: a zero
## timeout is a non-blocking probe, and an empty Ok is a disconnect signal.
## The probe accepts one connection, probes it once, and reports the result;
## drive it with any TCP client that connects and sends nothing.
cli main probe() [net, error] -> Result[Int, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  print "READY ${listener.port}"
  let conn = listener.accept(timeout: time.seconds(10))?
  match conn.recv(64, timeout: time.millis(0)) {
    Ok(data) => print "recv0 Ok len=${data.len()}"
    Err(e) => print "recv0 Err ${e.message}"
  }

  conn.close()?
  listener.close()?
  Ok(0)
}
