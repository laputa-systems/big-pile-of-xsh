##! Runs every kind of call against an echo server that another gRPC
##! implementation provides.

use net
use xgrpc.frame
use xgrpc.rpc

type Turn = {state: rpc.Inbound, turn: Int}

# The status code that ends a call without an answer.
proc answer(conn: Http2Connection, id: Int) -> Result[Int, Error] {
  while true {
    match conn.next_event(timeout: 5s) {
      Ok(.Response({id: from, status, headers, end})) if from == id => return Ok(rpc.status_of(headers, status).code) when end
      Ok(.Trailers({id: from, headers})) if from == id => return Ok(rpc.status_of(headers, 200).code)
      Ok(.Reset({id: from, code})) if from == id => return Ok(rpc.status_of_reset(code).code)
      Err(problem) => return Err(problem)
      else => {}
    }
  }
}

cli main(port: Int, ca = p"", secure = false) [fs, net, env, time, error, io] {
  let sock = net.connect("127.0.0.1", port, timeout: 5s)?
  if secure { sock.tls_connect("localhost", ca_certificate: ca, timeout: 5s, alpn: ["h2"]) }
  let conn = sock.http2_client()?
  let sent = [rpc.entry("x-sent", "yes")]

  for size in [0, 1, 5, 70000, 3000000] {
    let payload = b"x".repeat(size)?
    let reply = rpc.call(conn, "localhost", "/echo.Echo/Unary", [payload], metadata: sent)?
    assert reply.messages == [payload], f"unary of {size}"
    assert rpc.header(reply.headers, "x-seen") == "yes"
    assert rpc.header(reply.trailers, "x-size") == f"{size}"
  }

  if let Err(.Refused {status, ..}) = rpc.call(conn, "localhost", "/echo.Echo/Unary", [b"fail"]) {
    assert status == rpc.RpcStatus(5, "no such thing: 100% gone, naïve"), status.message
  } else {
    fail "the call must fail"
  }

  assert rpc.call(conn, "localhost", "/echo.Echo/Nothing", [b""]) is Err(.Refused {status: {code: 12, ..}, ..})
  match rpc.call(conn, "localhost", "/echo.Echo/Unary", [b"sleep"], timeout_ms: 100) {
    # Either side may be the first to notice.
    Err(.Deadline) => {}
    Err(.Refused {status: {code, ..}, ..}) => assert code == 4 or code == 1
    else => fail "the call must time out"
  }

  let download = rpc.call(conn, "localhost", "/echo.Echo/Download", [b"ab"])?
  assert [message.len() for message in download.messages] == [2 * i for i in range(100)]
  let block = b"u".repeat(30000)?
  let upload = rpc.call(conn, "localhost", "/echo.Echo/Upload", [block for _ in range(100)])?
  assert upload.messages == [b"3000000"]

  # A compressed message is refused, and why depends on whether its encoding was named.
  for {headers, code} in [
    {headers: [], code: 13},
    {headers: [rpc.entry("grpc-encoding", "unheard-of")], code: 12},
  ] {
    let id = conn.request("POST", "/echo.Echo/Unary", "localhost", headers: rpc.request_headers(headers), timeout: 5s)?
    conn.send(id, b"\x01\0\0\0\x01x", end: true, timeout: 5s)
    assert answer(conn, id)? == code
  }

  # Twenty two-way calls at once, each of twenty turns.
  var turns: Map[Int, Turn] = {}
  for _ in range(20) {
    let id = conn.request("POST", "/echo.Echo/Chat", "localhost", headers: rpc.request_headers([]), timeout: 5s)?
    conn.send(id, frame.encode_message(bytes.from_text(f"{id}-0"), 100)?, timeout: 5s)
    turns[id] = Turn(rpc.inbound(), 0)
  }

  var ended = 0
  while ended < 20 {
    match conn.next_event(timeout: 10s) {
      Ok(.Data({id, data, ..})) => {
        let turn = turns[id]
        let next = rpc.receive(turn.state, data, 100)?
        var count = turn.turn
        for message in next.messages {
          assert message as Str == f"{id}-{count}"
          count += 1
          if count == 20 {
            conn.send(id, b"", end: true)
          } else {
            conn.send(id, frame.encode_message(bytes.from_text(f"{id}-{count}"), 100)?, timeout: 5s)
          }
        }

        turns[id] = Turn(next.inbound, count)
      }
      Ok(.Trailers({id, headers})) => {
        assert rpc.status_of(headers, 200).code == 0 and turns[id].turn == 20
        ended += 1
      }
      Ok(.Response({status, ..})) => assert status == 200
      Ok(_) => fail "a call was cut short"
      Err(problem) => return Err(problem)
    }
  }

  # A cancelled call leaves the connection usable.
  let gone = conn.request("POST", "/echo.Echo/Chat", "localhost", headers: rpc.request_headers([]), timeout: 5s)?
  conn.send(gone, frame.encode_message(b"x", 100)?, timeout: 5s)
  conn.reset(gone)
  assert rpc.call(conn, "localhost", "/echo.Echo/Unary", [b"after"])?.messages == [b"after"]
  conn.finish()
  assert conn.next_event(timeout: 5s)? is .Closed({code: 0})
  print "ok"
}
