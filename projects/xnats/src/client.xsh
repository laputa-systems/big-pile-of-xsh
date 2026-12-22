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

## Client-side connection state: the socket, unread bytes, next sid, and whether
## the server takes headers.
export type Client = {conn: TcpConnection, buf: Bytes, next_sid: Int, inbox_n: Int, headers: Bool = false}

# Reads one complete frame, buffering partial input across recv calls.
type ReadFrame = {frame: frame.Frame, buf: Bytes}

proc read_frame(client: Client) -> Result[ReadFrame] {
  var buf = client.buf
  loop {
    # An incomplete frame has a bounded length, so `buf` has one too.
    if let Ok(parsed) = frame.parse_frame(buf) {
      guard parsed == null else {
        let fr = parsed
        return Ok({frame: fr, buf: buf[fr.consumed..]})
      }
    } else {
      fail "malformed frame from server"
    }

    let chunk = client.conn.recv(65536, timeout: 5 * 1s)?
    if chunk.is_empty() { fail "connection closed by server" }
    buf = bytes.concat([buf, chunk])
  }
}

# Reads frames until a message or a PONG. Answers PING, stops at -ERR, and passes
# over the rest (+OK and INFO).
proc read_event(client: Client) -> Result[ReadFrame, Error] {
  var buf = client.buf
  loop {
    let got = read_frame({...client, buf: buf})?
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

proc read_line(client: Client) -> Result[ReadLine] {
  var buf = client.buf
  loop {
    let idx = buf.find(b"\r\n")
    if idx != null {
      let at = idx
      return Ok({line: buf.slice(0, at), buf: buf[at + 2..]})
    }

    if buf.len() > frame.MAX_HEADER + 1 { fail "line too long" }
    let chunk = client.conn.recv(65536, timeout: 5 * 1s)?
    if chunk.is_empty() { fail "connection closed by server" }
    buf = bytes.concat([buf, chunk])
  }
}

## Connects to a NATS server, reads INFO, and sends CONNECT.
export proc connect(host: Str, port: Int, timeout = 5s) [net, error] -> Result[Client, Error] {
  let conn = net.connect(host, port, timeout: 5 * 1s)?
  let start: Client = Client(conn:, buf: b"", next_sid: 1, inbox_n: 1)
  let info = read_line(start)?
  let text = info.line as Str
  if ! text.starts_with("INFO ") { fail "expected INFO" }
  let offered = if let Ok(fields is Record) = json.decode(text.byte_slice(5, text.byte_len() - 5)) {
    fields.get("headers") ?? false
  } else {
    fail "malformed INFO"
  }
  let headers = offered == true
  let _ = conn.send(
    bytes.from_text(
      f"CONNECT {{\"verbose\":false,\"pedantic\":false,\"user\":\"\",\"pass\":\"\",\"name\":\"xnats\",\"lang\":\"xsh\",\"version\":\"0.1.0\",\"headers\":{headers},\"no_responders\":{headers}}}\r\n",
    ),
    timeout:,
  )?
  Ok({...start, buf: info.buf, headers: headers})
}

## Sends PING and waits for PONG. Messages that arrive first are kept, in order,
## for `next_msg`.
export proc ping(client: Client) [net, error] -> Result[Client, Error] {
  let _ = client.conn.send(b"PING\r\n", timeout: 5 * 1s)?
  var kept = []
  var held = 0
  var buf = client.buf
  loop {
    let got = read_event({...client, buf: buf})?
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
  let line = if queue == null {
    bytes.from_text(f"SUB {subject} {sid}\r\n")
  } else {
    bytes.from_text(f"SUB {subject} {queue} {sid}\r\n")
  }
  let _ = client.conn.send(line, timeout: 5 * 1s)?
  {client: {...client, next_sid: sid + 1}, sid: sid}
}

## Publishes one message; `reply_to` is null for a plain publish.
export proc publish(
  client: Client,
  subject: Str,
  reply_to: Str?,
  payload: Bytes,
) [net, error] -> Result[Client, Error] {
  let _ = client.conn.send(frame.encode_pub(subject, reply_to, payload), timeout: 5 * 1s)?
  Ok(client)
}

# Waits for the next message; returns the frame and updated client.
type NextMsg = {client: Client, frame: frame.Frame}

## Waits for the next message. A PONG that nobody waited for is passed over.
export proc next_msg(client: Client) [net, error] -> Result[NextMsg, Error] {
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
export proc request(client: Client, subject: Str, payload: Bytes) [net, error] -> Result[NextMsg, Error] {
  let inbox = f"_INBOX.{client.inbox_n}"
  let sub = subscribe(client, inbox, null)
  let pub = publish(sub.client, subject, inbox, payload)?
  let got = next_msg(pub)?
  fail "no responders available for request" when frame.no_responders(got.frame.header, got.frame.payload)
  Ok({client: {...got.client, inbox_n: client.inbox_n + 1}, frame: got.frame})
}

## Closes the connection.
export proc close(client: Client) [net, error] -> Result[Unit, Error] {
  client.conn.close()
}
