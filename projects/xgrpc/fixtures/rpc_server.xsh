##! An echo service for gRPC clients of other implementations. One loop serves
##! every connection and stream, and none waits for a slow one.

use net
use xgrpc.frame
use xgrpc.rpc

type Peer = {key: Int, conn: Http2Connection}

## One call. `out` waits for the client to take it, and `last` ends the call
## once it is gone.
type Call = {
  id: Int,
  path: Str,
  headers: List[rpc.Header],
  state: rpc.Inbound,
  total: Int,
  out: Bytes,
  last: List[rpc.Header]?,
}

const LIMIT = 4194304

pure framed(message: Bytes) -> Bytes {
  frame.encode_message(message, LIMIT) ?? b""
}

pure ended(call: Call, code: Int, message: Str, more: List[rpc.Header]) -> Call {
  {...call, last: rpc.status_trailers(rpc.RpcStatus(code, message), more)}
}

## What the service does with one message.
pure take(call: Call, message: Bytes) -> Call {
  match call.path {
    "/echo.Echo/Unary" => {
      let size = [rpc.entry("x-size", f"{message.len()}")]
      if message == b"fail" {
        ended(call, 5, "no such thing: 100% gone, naïve", size)
      } else if message == b"sleep" {
        call
      } else {
        ended({...call, out: framed(message)}, 0, "", size)
      }
    }
    "/echo.Echo/Download" => {
      let all = bytes.concat([framed(message.repeat(i) ?? b"") for i in range(100)])
      ended({...call, out: all}, 0, "", [])
    }
    "/echo.Echo/Upload" => {...call, total: call.total + message.len()}
    else => {...call, out: bytes.concat([call.out, framed(message)])}
  }
}

pure close_side(call: Call) -> Call {
  match call.path {
    "/echo.Echo/Upload" => ended({...call, out: framed(bytes.from_text(f"{call.total}"))}, 0, "", [])
    "/echo.Echo/Chat" => ended(call, 0, "", [])
    else => call
  }
}

## Sends what the client takes now. Returns null once the call is over.
proc flush(conn: Http2Connection, call: Call) -> Result[Call?, NetError] {
  var out = call.out
  if ! out.is_empty() {
    let taken = conn.send_some(call.id, out, timeout: 0ms) ?? { |problem|
      if problem is .Timeout {..} { 0 } else { return Err(problem) }
    }
    out = out[taken..]
  }

  if out.is_empty() {
    if let last = call.last {
      conn.send_trailers(call.id, last)
      return Ok(null)
    }
  }

  Ok({...call, out: out})
}

cli main(cert = p"", key = p"", secure = false) [fs, net, time, error, io] {
  let listener = net.listen("127.0.0.1", 0)?
  print ${listener.port}
  io.flush_stdout()
  var peers: List[Peer] = []
  var calls: Map[Int, Map[Int, Call]] = {}
  var next_key = 0
  while true {
    let ready = net.wait_ready([], listeners: [listener], http2: [peer.conn for peer in peers], timeout: 60s)?
    if ! ready.listeners.is_empty() {
      if let Ok(sock) = listener.accept(timeout: 0ms) {
        let shaken = if secure { sock.tls_accept(cert_chain: cert, key:, timeout: 5s, alpn: ["h2"]) } else { Ok() }
        if shaken is Ok(_) {
          calls[next_key] = {}
          peers += [Peer(next_key, sock.http2_server()?)]
          next_key += 1
        }
      }
    }

    var gone = []
    for position in ready.http2 {
      let peer = peers[position]
      while true {
        var call: Call? = null
        match peer.conn.next_event(timeout: 0ms) {
          Err(.Timeout {..}) => break
          # Lost, or ended. No other call decides that.
          Err(_) | Ok(.Closed(_)) => {
            gone += [peer.key]
            break
          }
          Ok(.Request({id, path, headers, ..})) => {
            let known = path in ["/echo.Echo/Unary", "/echo.Echo/Download", "/echo.Echo/Upload", "/echo.Echo/Chat"]
            let started = Call(
              id:,
              path:,
              headers:,
              state: rpc.inbound(),
              total: 0,
              out: b"",
              last: null,
            )
            if peer.conn.respond(id, 200, headers: rpc.response_headers([rpc.entry("x-seen", rpc.header(headers, "x-sent") ?? "")])) is Ok(_) {
              call = if known { started } else { ended(started, 12, f"unknown method {path}", []) }
            }
          }
          Ok(.Data({id, data, end})) => {
            if let Ok(open) = calls[peer.key].get(id) {
              match rpc.receive(open.state, data, LIMIT) {
                Ok(next) => {
                  var current: Call = {...open, state: next.inbound}
                  for message in next.messages { current = take(current, message) }
                  call = if end { close_side(current) } else { current }
                }
                Err(problem) => {
                  let {code, message} = rpc.status_of_frame(problem, open.headers)
                  call = ended(open, code, message, [])
                }
              }
            }
          }
          Ok(.Writable({id})) => if let Ok(open) = calls[peer.key].get(id) { call = open }
          Ok(.Reset({id, ..})) => calls[peer.key] = calls[peer.key].remove(id)
          else => {}
        }

        if let current = call {
          match flush(peer.conn, current) {
            Ok(null) => calls[peer.key] = calls[peer.key].remove(current.id)
            Ok(more) => if let kept = more { calls[peer.key][current.id] = kept }
            # The client reset the stream. The connection may be fine.
            Err(_) => calls[peer.key] = calls[peer.key].remove(current.id)
          }
        }
      }
    }

    if ! gone.is_empty() {
      peers = [peer for peer in peers if peer.key not in gone]
      for left in gone { calls = calls.remove(left) }
    }
  }
}
