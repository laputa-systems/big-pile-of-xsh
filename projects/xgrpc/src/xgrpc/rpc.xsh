##! gRPC calls over an HTTP/2 connection that the caller opened.
##!
##! The pure half turns events into messages and statuses and serves clients and
##! servers alike. `call` runs one client call to its end.

use bytes
use net
use xgrpc.frame
use xgrpc.wire

## One header or trailer.
export type Header = {name: Str, value: Str}

## A header from its name and value.
export pure entry(name: Str, value: Str) -> Header {
  Header(name:, value:)
}

## How a call ended. `code` is a gRPC status code, 0 for success.
export type RpcStatus = {code: Int, message: Str}

## Why a call has no reply. `Refused` is any status but OK; the others are local.
export error RpcError =
  Refused(status: RpcStatus, trailers: List[Header]) |
  Frame(error: frame.FrameError) |
  Connection(message: Str) |
  Deadline

## What one side of a call has received and not yet cut into messages.
export type Inbound = {chunks: List[Bytes], size: Int, needed: Int}

## The start of a receiving side.
export pure inbound() -> Inbound {
  Inbound(chunks: [], size: 0, needed: 5)
}

## What one piece of a body added.
export type Received = {inbound: Inbound, messages: List[Bytes]}

## Adds a piece of a body and returns every message it completes. The pieces of
## an unfinished message are kept apart, so a long one is joined once.
export pure receive(state: Inbound, data: Bytes, max_length: Int) -> Result[Received, frame.FrameError] {
  let size = state.size + data.len()
  let chunks = state.chunks.push(data)
  if size < state.needed { return Ok(Received(Inbound(chunks:, size:, needed: state.needed), [])) }
  let joined = bytes.concat(chunks)
  var offset = 0
  var needed = 5
  let messages: List[Bytes] = collect {
    while size - offset >= 5 {
      fail .CompressedFlag() when joined.byte_at(offset) != 0
      let length = bytes.unpack_be(joined, 4, offset: offset + 1) ?? 0
      fail .MessageTooLarge(limit: max_length) when length > max_length
      needed = 5 + length
      break when size - offset < needed
      yield joined.slice(offset + 5, length)
      offset += needed
      needed = 5
    }
  }
  Ok(Received(Inbound(chunks: [joined.slice(offset, size - offset)], size: size - offset, needed:), messages))
}

## The body is over: whether it ended between messages.
export pure is_whole(state: Inbound) -> Bool {
  state.size == 0
}

pure percent_encode(message: Str) -> Str {
  let data = bytes.from_text(message)
  let parts: List[Str] = collect {
    for at in range(data.len()) {
      let byte = data.byte_at(at) ?? 0
      let one = data.slice(at, 1)
      yield if byte >= 32 and byte <= 126 and byte != 37 { one.utf8() ?? "" } else { "%" + one.hex().upper() }
    }
  }
  parts.join("")
}

## The trailers that end a call from the server's side.
export pure status_trailers(status: RpcStatus, trailers: List[Header] = []) -> List[Header] {
  let code: Header = entry("grpc-status", f"{status.code}")
  let head = if status.message == "" { [code] } else { [code, entry("grpc-message", percent_encode(status.message))] }
  head.extend(trailers)
}

## The value of the first header called `name`.
export pure header(headers: List[Header], name: Str) -> Str? {
  for one in headers {
    return one.value when one.name == name
  }

  null
}

## Reads the status from trailers, or from the headers of a response without a
## body. Without one the HTTP status decides, as the gRPC protocol maps it.
export pure status_of(headers: List[Header], http: Int) -> RpcStatus {
  if let text = header(headers, "grpc-status") {
    let message = (header(headers, "grpc-message") ?? "").percent_decode() ?? ""
    return RpcStatus(text.parse_int() ?? 2, message)
  }

  let code = match http {
    400 => 13,
    401 => 16,
    403 => 7,
    404 => 12,
    429 | 502 | 503 | 504 => 14,
    else => 2,
  }
  RpcStatus(code, f"HTTP status {http} without grpc-status")
}

## The status of a stream the peer reset, by its HTTP/2 error code.
export pure status_of_reset(code: Int) -> RpcStatus {
  let status = match code {
    7 => 14,
    8 => 1,
    11 => 8,
    12 => 7,
    else => 13,
  }
  RpcStatus(status, f"the peer reset the stream with HTTP/2 code {code}")
}

## The status with which a server ends a call whose message it cannot read. `headers` are
## those of the request. Compressed messages are not supported.
export pure status_of_frame(problem: frame.FrameError, headers: List[Header]) -> RpcStatus {
  let encoding = header(headers, "grpc-encoding") ?? "identity"
  match problem {
    frame.FrameError.CompressedFlag if encoding == "identity" => RpcStatus(13, "a compressed message without grpc-encoding")
    frame.FrameError.CompressedFlag => RpcStatus(12, f"messages compressed with {encoding} are not supported")
    frame.FrameError.MessageTooLarge {limit} => RpcStatus(8, f"the message is longer than {limit} bytes")
    else => RpcStatus(13, "the message is not framed correctly")
  }
}

# The protocol allows eight digits, so a long time is given in seconds.
pure timeout_text(limit: Int) -> Str {
  if limit <= 99999999 { f"{limit}m" } else { f"{limit / 1000}S" }
}

## The request headers of a call. The value of metadata whose name ends in `-bin` is
## base64 text.
export pure request_headers(metadata: List[Header], timeout_ms: Int? = null) -> List[Header] {
  let fixed = [
    entry("te", "trailers"),
    entry("content-type", "application/grpc"),
    entry("user-agent", "xgrpc/0.1"),
    entry("grpc-accept-encoding", "identity"),
  ]
  let deadline = if let limit = timeout_ms { [entry("grpc-timeout", timeout_text(limit))] } else { [] }
  fixed.extend(deadline).extend(metadata)
}

## The headers that begin a server's answer.
export pure response_headers(metadata: List[Header] = []) -> List[Header] {
  [entry("content-type", "application/grpc"), entry("grpc-accept-encoding", "identity")].extend(metadata)
}

## What a finished call brought back.
export type Reply = {headers: List[Header], messages: List[Bytes], trailers: List[Header]}

## Runs one call to its end: sends `messages`, ends this side and collects the
## answer. It expects no other call on the connection meanwhile; a program with
## several takes the events itself and uses the pure half of this module.
export proc call(
  conn: Http2Connection,
  authority: Str,
  path: Str,
  messages: List[Bytes],
  metadata: List[Header] = [],
  timeout_ms = 10000,
  max_length = 4194304,
) [net, time, error] -> Result[Reply, RpcError] {
  let deadline = (time.monotonic() ?? 0) + timeout_ms * 1000000
  let id = conn.request(
    "POST",
    path,
    authority,
    headers: request_headers(metadata, timeout_ms),
    timeout: left(deadline),
  ) ?? { |problem|
    return Err(if problem is .Timeout {..} { .Deadline() } else { .Connection(problem.message) })
  }
  for message in messages {
    let framed = frame.encode_message(message, max_length) ?? { |problem| fail .Frame(problem) }
    match conn.send(id, framed, timeout: left(deadline)) {
      Ok(_) => {}
      Err(.Timeout {..}) => fail .Deadline()
      # The server may have answered without waiting for the rest.
      Err(_) => break
    }
  }

  let _ = conn.send_some(id, b"", end: true, timeout: 0ms)

  var headers: List[Header] = []
  var http = 0
  var state = inbound()
  var received = []
  while true {
    match conn.next_event(timeout: left(deadline)) {
      Ok(.Response({id: from, status, headers: head, end})) if from == id => {
        headers = head
        http = status
        return finished(status_of(head, http), headers, received, head, state) when end
      }
      Ok(.Data({id: from, data, end})) if from == id => {
        match receive(state, data, max_length) {
          Ok(next) => {
            state = next.inbound
            received += next.messages
          }
          Err(problem) => {
            let _ = conn.reset(id)
            fail .Frame(problem)
          }
        }

        return finished(status_of([], http), headers, received, [], state) when end
      }
      Ok(.Trailers({id: from, headers: trailers})) if from == id => return finished(
        status_of(trailers, http),
        headers,
        received,
        trailers,
        state,
      )
      Ok(.Reset({id: from, code})) if from == id => fail .Refused(status_of_reset(code), [])
      Ok(.Closed({code})) => fail .Connection(f"the server closed the connection with HTTP/2 code {code}")
      Err(.Timeout {..}) => {
        let _ = conn.reset(id)
        fail .Deadline()
      }
      Err(problem) => fail .Connection(problem.message)
      # Events of streams this call does not know.
      else => {}
    }
  }
}

proc left(deadline: Int) -> Duration {
  let millis = (deadline - (time.monotonic() ?? 0)) / 1000000
  if millis > 0 { millis * 1ms } else { 0ms }
}

pure finished(
  status: RpcStatus,
  headers: List[Header],
  messages: List[Bytes],
  trailers: List[Header],
  state: Inbound,
) -> Result[Reply, RpcError] {
  fail .Refused(status, trailers) when status.code != 0
  fail .Refused(RpcStatus(13, "the response ended inside a message"), trailers) when ! is_whole(state)
  Ok(Reply(headers:, messages:, trailers:))
}
