##! NATS client: INFO/CONNECT handshake, SUB/PUB, PING/PONG, request/reply.
#
# A client owns one TcpConnection and a read buffer. The read path is
# incremental: `recv` returns whatever arrived, so the client accumulates
# bytes and parses complete frames with `frame.parse_frame`. All operations
# are synchronous; the caller drives the connection. `cli main` entry
# points run exactly once (see probes/probe_cli_main.xsh).

use frame

## Client-side connection state: the socket, unread bytes, and next sid.
export type Client = {conn: TcpConnection, buf: Bytes, next_sid: Int, inbox_n: Int}

# Reads one complete frame, buffering partial input across recv calls.
type ReadFrame = {frame: frame.Frame, buf: Bytes}

proc read_frame(client: Client) -> Result[ReadFrame] {
  var buf = client.buf
  loop {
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
    if buf.len() + chunk.len() > frame.MAX_PAYLOAD + frame.MAX_HEADER + 16 { fail "buffer overflow" }
    buf = bytes.concat([buf, chunk])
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

    let chunk = client.conn.recv(65536, timeout: 5 * 1s)?
    if chunk.is_empty() { fail "connection closed by server" }
    if buf.len() + chunk.len() > frame.MAX_HEADER { fail "line too long" }
    buf = bytes.concat([buf, chunk])
  }
}

## Connects to a NATS server, reads INFO, and sends CONNECT.
export proc connect(host: Str, port: Int) [net, error] -> Result[Client, Error] {
  let conn = net.connect(host, port, timeout: 5 * 1s)?
  let start: Client = Client(conn:, buf: b"", next_sid: 1, inbox_n: 1)
  let info = read_line(start)?
  let text = info.line as Str
  if ! text.starts_with("INFO ") { fail "expected INFO" }
  let _ = conn.send(
    bytes.from_text(
      "CONNECT {\"verbose\":false,\"pedantic\":false,\"user\":\"\",\"pass\":\"\",\"name\":\"xnats\",\"lang\":\"xsh\",\"version\":\"0.1.0\",\"headers\":false}\r\n",
    ),
    timeout: 5 * 1s,
  )?
  Ok({conn: conn, buf: info.buf, next_sid: 1, inbox_n: 1})
}

## Sends PING and waits for PONG.
export proc ping(client: Client) [net, error] -> Result[Client, Error] {
  let _ = client.conn.send(b"PING\r\n", timeout: 5 * 1s)?
  loop {
    let res = read_frame(client)?
    if res.frame.kind == "PONG" {
      return Ok({conn: client.conn, buf: res.buf, next_sid: client.next_sid, inbox_n: client.inbox_n})
    }

    if res.frame.kind == "ERR" { fail "server ERR" }
  }
}

# Subscribes to a subject; returns the assigned sid and updated client.
type SubResult = {client: Client, sid: Int}

## proc helper.
export proc subscribe(client: Client, subject: Str, queue: Str?) [net, error] -> SubResult {
  let sid = client.next_sid
  let line = if queue == null {
    bytes.from_text(f"SUB {subject} {sid}\r\n")
  } else {
    bytes.from_text(f"SUB {subject} {queue} {sid}\r\n")
  }
  let _ = client.conn.send(line, timeout: 5 * 1s)?
  {client: {conn: client.conn, buf: client.buf, next_sid: sid + 1, inbox_n: client.inbox_n}, sid: sid}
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

# Waits for the next MSG frame; returns the frame and updated client.
type NextMsg = {client: Client, frame: frame.Frame}

## proc helper.
export proc next_msg(client: Client) [net, error] -> Result[NextMsg, Error] {
  loop {
    let res = read_frame(client)?
    if res.frame.kind == "MSG" {
      return Ok(
        {client: {conn: client.conn, buf: res.buf, next_sid: client.next_sid, inbox_n: client.inbox_n}, frame: res.frame},
      )
    }

    continue when res.frame.kind == "PONG"

    if res.frame.kind == "ERR" {
      fail "server ERR"
    }
  }
}

## Request/reply: subscribes to a fresh _INBOX subject, publishes to the
## service subject with the inbox as reply-to, and waits for one reply.
export proc request(client: Client, subject: Str, payload: Bytes) [net, error] -> Result[NextMsg, Error] {
  let inbox = f"_INBOX.{client.inbox_n}"
  let sub = subscribe(client, inbox, null)
  let pub = publish(sub.client, subject, inbox, payload)?
  let got = next_msg(pub)?
  {
    client: {conn: client.conn, buf: got.client.buf, next_sid: got.client.next_sid, inbox_n: client.inbox_n + 1},
    frame: got.frame,
  }
}

## Closes the connection.
export proc close(client: Client) [net, error] -> Result[Unit, Error] {
  client.conn.close()
}
