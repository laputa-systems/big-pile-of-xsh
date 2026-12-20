##! Probe: listener.accept with timeout 0 is a non-blocking poll.
##
## accept(timeout: 0) returns Err(Timeout) when no connection is waiting and
## Ok(conn) when one is queued. Together with recv(timeout: 0) this gives a
## single-threaded, poll-based event loop with no threads or channels.
cli main probe() [net, error] -> Result[Int, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  match listener.accept(timeout: time.millis(0)) {
    Ok(_) => print "accept0 ok"
    Err(e) => print "accept0 err ${e.message}"
  }

  listener.close()?
  Ok(0)
}
