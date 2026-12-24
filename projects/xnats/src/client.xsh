##! NATS client: INFO/CONNECT handshake, SUB/PUB, PING/PONG, request/reply.
#
# A client owns one TcpConnection and a read buffer. The read path is
# incremental: `recv` returns whatever arrived, so the client accumulates
# bytes and parses complete frames with `frame.parse_frame`. All operations
# are synchronous; the caller drives the connection. `cli main` entry
# points run exactly once (see probes/probe_cli_main.xsh).

use frame

## Most bytes of messages that `ping` keeps while it waits for PONG.
export const MAX_KEPT = 8388608

## Largest message that a client reads, header block included. A server may be
## told to allow more, although nats-server warns above this size.
export const MAX_DELIVERY = 8388608

## Client-side connection state: the socket, unread bytes, next sid, and from
## INFO whether the server takes headers and the largest message it takes.
export type Client = {
  conn: TcpConnection,
  buf: Bytes,
  next_sid: Int,
  inbox_n: Int,
  headers: Bool = false,
  max_payload: Int = frame.MAX_PAYLOAD,
}

# How long one read may take: five seconds, or what is left until the time `ends`
# of the monotonic clock.
proc patience(ends: Int?) -> Result[Duration, Error] {
  return Ok(5s) when ends == null
  let left = ends - time.monotonic()? / 1000000
  fail "the server did not answer in time" when left <= 0
  Ok(time.millis(left))
}

# Reads one complete frame, buffering partial input across recv calls.
type ReadFrame = {frame: frame.Frame, buf: Bytes}

proc read_frame(client: Client, ends: Int?) -> Result[ReadFrame] {
  var buf = client.buf
  loop {
    # An incomplete frame has a bounded length, so `buf` has one too.
    if let Ok(parsed) = frame.parse_frame(buf, max_payload: MAX_DELIVERY) {
      guard parsed == null else {
        let fr = parsed
        return Ok({frame: fr, buf: buf[fr.consumed..]})
      }
    } else {
      fail "malformed frame from server"
    }

    let chunk = client.conn.recv(65536, timeout: patience(ends)?)?
    if chunk.is_empty() { fail "connection closed by server" }
    buf = bytes.concat([buf, chunk])
  }
}

# Reads frames until a message or a PONG. Answers PING, stops at -ERR, and passes
# over the rest (+OK and INFO).
proc read_event(client: Client, ends: Int? = null) -> Result[ReadFrame, Error] {
  var buf = client.buf
  loop {
    let got = read_frame({...client, buf: buf}, ends)?
    buf = got.buf
    match got.frame.kind {
      "MSG" | "HMSG" | "PONG" => return Ok(got)
      "PING" => let _ = client.conn.send(b"PONG\r\n", timeout: 5 * 1s)?
      "-ERR" => fail f"server error: {got.frame.tokens[1..].join(" ")}"
      else => {}
    }
  }
}

# Reads one CRLF-terminated line (used for the initial INFO frame).
type ReadLine = {line: Bytes, buf: Bytes}

proc read_line(client: Client, ends: Int?) -> Result[ReadLine] {
  var buf = client.buf
  loop {
    let idx = buf.find(b"\r\n")
    if idx != null {
      let at = idx
      return Ok({line: buf.slice(0, at), buf: buf[at + 2..]})
    }

    if buf.len() > frame.MAX_HEADER + 1 { fail "line too long" }
    let chunk = client.conn.recv(65536, timeout: patience(ends)?)?
    if chunk.is_empty() { fail "connection closed by server" }
    buf = bytes.concat([buf, chunk])
  }
}

## Takes over what an INFO says, given as the JSON after the word.
export pure informed(client: Client, text: Str) -> Result[Client, Error] {
  if let Ok(fields is Record) = json.decode(text) {
    if let largest is Int = fields.get("max_payload") ?? frame.MAX_PAYLOAD {
      return Ok({...client, headers: (fields.get("headers") ?? false) == true, max_payload: largest})
    }
  }

  fail "malformed INFO"
}

# Reads INFO and sends CONNECT.
proc greet(conn: TcpConnection, ends: Int?) -> Result[Client, Error] {
  let start: Client = Client(conn:, buf: b"", next_sid: 1, inbox_n: 1)
  let info = read_line(start, ends)?
  let text = info.line as Str
  if ! text.starts_with("INFO ") { fail "expected INFO" }
  let ready = informed({...start, buf: info.buf}, text.byte_slice(5, text.byte_len() - 5))?
  let _ = conn.send(
    bytes.from_text(
      f"CONNECT {{\"verbose\":false,\"pedantic\":false,\"user\":\"\",\"pass\":\"\",\"name\":\"xnats\",\"lang\":\"xsh\",\"version\":\"0.1.0\",\"headers\":{ready.headers},\"no_responders\":{ready.headers}}}\r\n",
    ),
    timeout: patience(ends)?,
  )?
  Ok(ready)
}

## Connects to a NATS server, reads INFO, and sends CONNECT.
export proc connect(host: Str, port: Int) [net, time, error] -> Result[Client, Error] {
  greet(net.connect(host, port, timeout: 5s)?, null)
}

## Connects and waits for the first PONG. The connection may take `timeout_ms`
## and everything after it as long again, as in nats.go.
export proc handshake(host: Str, port: Int, timeout_ms: Int) [net, time, error] -> Result[Client, Error] {
  let conn = net.connect(host, port, timeout: time.millis(timeout_ms))?
  let ends = time.monotonic()? / 1000000 + timeout_ms
  match greet(conn, ends) {
    Ok(link) => {
      match pong(link, ends) {
        Ok(ready) => Ok(ready)
        Err(failure) => {
          let _ = conn.close()
          Err(failure)
        }
      }
    }
    Err(failure) => {
      let _ = conn.close()
      Err(failure)
    }
  }
}

## Sends PING and waits for PONG. Messages that arrive first are kept, in order,
## for `next_msg`.
export proc ping(client: Client) [net, time, error] -> Result[Client, Error] {
  pong(client, null)
}

proc pong(client: Client, ends: Int?) -> Result[Client, Error] {
  let _ = client.conn.send(b"PING\r\n", timeout: patience(ends)?)?
  var kept = []
  var held = 0
  var buf = client.buf
  loop {
    let got = read_event({...client, buf: buf}, ends:)?
    if got.frame.kind == "PONG" { return Ok({...client, buf: bytes.concat([@kept, got.buf])}) }
    let data = frame.encode_line(got.frame.tokens)
    kept += [data, got.frame.header, got.frame.payload, b"\r\n"]
    held += data.len() + got.frame.header.len() + got.frame.payload.len() + 2
    if held > MAX_KEPT { fail "too many messages before PONG" }
    buf = got.buf
  }
}

# Subscribes to a subject; returns the assigned sid and updated client.
type SubResult = {client: Client, sid: Int}

## Sends SUB, for one member of a queue group when `queue` is given.
export proc subscribe(client: Client, subject: Str, queue: Str?) [net, error] -> SubResult {
  let sid = client.next_sid
  let line = bytes.from_text(
    if queue == null {
      f"SUB {subject} {sid}\r\n"
    } else {
      f"SUB {subject} {queue} {sid}\r\n"
    },
  )
  let _ = client.conn.send(line, timeout: 5 * 1s)?
  {client: {...client, next_sid: sid + 1}, sid: sid}
}

## Publishes one message; `reply_to` is null for a plain publish. One that is
## larger than the server takes is refused.
export proc publish(
  client: Client,
  subject: Str,
  reply_to: Str?,
  payload: Bytes,
) [net, error] -> Result[Client, Error] {
  fail "maximum payload exceeded" when payload.len() > client.max_payload
  let _ = client.conn.send(frame.encode_pub(subject, reply_to, payload), timeout: 5 * 1s)?
  Ok(client)
}

# Waits for the next message; returns the frame and updated client.
type NextMsg = {client: Client, frame: frame.Frame}

## Waits for the next message. A PONG that nobody waited for is passed over.
export proc next_msg(client: Client) [net, time, error] -> Result[NextMsg, Error] {
  var buf = client.buf
  loop {
    let got = read_event({...client, buf: buf})?
    buf = got.buf
    return Ok({client: {...client, buf: buf}, frame: got.frame}) when got.frame.kind != "PONG"
  }
}

## Request/reply: subscribes to a fresh _INBOX subject, publishes to the
## service subject with the inbox as reply-to, and waits for one reply. Fails when
## the server says that nobody listens there.
export proc request(client: Client, subject: Str, payload: Bytes) [net, time, error] -> Result[NextMsg, Error] {
  let inbox = f"_INBOX.{client.inbox_n}"
  let sid = client.next_sid
  fail "maximum payload exceeded" when payload.len() > client.max_payload
  # Both lines go out in one write, so the server answers a single packet.
  let lines = [bytes.from_text(f"SUB {inbox} {sid}\r\n"), frame.encode_pub(subject, inbox, payload)]
  let _ = client.conn.send(bytes.concat(lines), timeout: 5 * 1s)?
  let got = next_msg({...client, next_sid: sid + 1})?
  fail "no responders available for request" when frame.no_responders(got.frame.header, got.frame.payload)
  Ok({client: {...got.client, inbox_n: client.inbox_n + 1}, frame: got.frame})
}

## Closes the connection.
export proc close(client: Client) [net, error] -> Result[Unit, Error] {
  client.conn.close()
}
