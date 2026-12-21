##! Probe: bounded loopback poll contract over owned TCP handles.
##
## One evaluator completes loopback handshakes without a helper thread. An
## empty listener and an idle connection answer zero-timeout accept/recv with
## Err(Timeout); a completed connection or buffered bytes answer Ok. The probe
## uses bounded retry loops instead of wall-clock assertions, so it records the
## only exposed readiness mechanism (per-handle zero-timeout probing) without
## depending on scheduling time. Print `PROBE OK` on success.
cli main probe() [net, time, error] -> Result[Int, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  match listener.accept(timeout: 0 * 1ms) {
    Ok(_) => fail "empty listener accepted a connection"
    Err(_) => print "accept0 idle Err"
  }

  let peer = net.connect("127.0.0.1", listener.port)?
  let conn = listener.accept(timeout: 2 * 1s)?
  match conn.recv(64, timeout: 0 * 1ms) {
    Ok(_) => fail "idle connection returned bytes"
    Err(_) => print "recv0 idle Err"
  }

  let _ = peer.send(b"ready", timeout: 2 * 1s)?
  var payload = null
  var attempts = 0
  while payload == null and attempts < 2000 {
    if let Ok(bytes) = conn.recv(64, timeout: 0 * 1ms) {
      payload = bytes
    } else {
      attempts += 1
      time.sleep(1 * 1ms)
    }
  }

  let got = payload ?? b""
  if got != b"ready" { fail "sent bytes never became readable" }
  print "recv0 buffered Ok"

  let _ = peer.close()
  var eof = false
  var close_attempts = 0
  while ! eof and close_attempts < 2000 {
    if let Ok(bytes) = conn.recv(64, timeout: 0 * 1ms) {
      eof = bytes.is_empty()
    } else {
      close_attempts += 1
      time.sleep(1 * 1ms)
    }
  }

  if ! eof { fail "peer close was never observed" }
  print "recv0 eof Ok"
  let _ = conn.close()
  let _ = listener.close()
  print "PROBE OK"
  Ok(0)
}
