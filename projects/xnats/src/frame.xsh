##! NATS protocol framing: pure line parser and frame encoders.
# Wire format (https://docs.nats.io/reference/reference-protocols/nats-protocol):
# text commands are CRLF-terminated lines; `PUB`/`MSG`/`HPUB`/`HMSG` carry a
# payload after a blank line, delimited by the declared byte count. A
# connection input is a byte stream: frames may be split across `recv` calls
# or coalesced. The parser below is incremental and bounded: it works on a
# caller-owned buffer, consumes only complete frames, and rejects oversized
# headers / payloads before allocating for them.

## Maximum header line length in bytes. A CONNECT or an INFO may be this long.
export const MAX_HEADER = 65536

## Most bytes that nats-server takes after the operation in any other line.
export const MAX_CONTROL = 4096

## Maximum declared payload in bytes for one PUB/MSG frame, unless the caller
## of `parse_frame` gives another.
export const MAX_PAYLOAD = 1048576

## Maximum number of tokens in one header line.
export const MAX_TOKENS = 8

## Parse failure for one header line or payload header. `Unknown` is what
## nats-server answers with "Unknown Protocol Operation".
export error FrameError = TooLong | TooBig | Unknown | BadToken(message: Str) | BadSize(message: Str)

## One parsed header (no payload yet, or payload already attached). `header` is
## the header block of HPUB and HMSG, which `payload` does not repeat.
export type Frame = {kind: Str, tokens: List[Str], header: Bytes, payload: Bytes, consumed: Int}

## Parses a size as nats-server does: one to nine decimal digits, with leading
## zeros allowed. Anything else gives -1.
export pure parse_size(token: Str) -> Int {
  let length = token.byte_len()
  let first = token.byte_at(0) ?? 0
  return -1 when length > 9 or first < 48 or first > 57
  return token.parse_int_decimal() ?? -1 when first != 48
  # The conversion refuses leading zeros.
  var value = 0
  for i in range(1, length) {
    let code = token.byte_at(i) ?? -1
    return -1 when code < 48 or code > 57
    value = value * 10 + (code - 48)
  }

  value
}

## Parses one header line (without CRLF) into tokens. The operation may be in
## any case and `kind` has it in upper case. CONNECT, INFO and -ERR have one
## argument, the rest of the line, and none when nothing follows. In any other
## line at most `max_control` bytes may follow the operation.
export pure parse_header(line: Bytes, max_control: Int) -> Result[Frame, FrameError] {
  fail .TooLong() when line.len() > MAX_HEADER
  fail .BadToken("empty header line") when line.is_empty()
  fail .BadToken("header starts with a space") when line.byte_at(0) == 32 or line.byte_at(0) == 9
  let text = if let Ok(t) = line.utf8() { t } else { "" }
  fail .BadToken("header is not valid UTF-8") when text.is_empty()

  fail .BadToken("carriage return inside a line") when "\r" in text

  let words = (if "\t" in text { text.replace("\t", with: " ") } else { text }).split(" ")
  let tokens = if "" in words { [word for word in words if ! word.is_empty()] } else { words }
  let kind = tokens[0].upper()
  if kind == "CONNECT" or kind == "INFO" or kind == "-ERR" {
    # The rest is JSON or a message, which may hold spaces, so it stays whole.
    let rest = line[tokens[0].byte_len()..].utf8() ?? ""
    return Ok(
      {
        kind: kind,
        tokens: if rest.trim().is_empty() {
          [kind]
        } else {
          [kind, rest.trim()]
        },
        header: b"",
        payload: b"",
        consumed: line.len() + 2,
      },
    )
  }

  fail .TooLong() when line.len() - tokens[0].byte_len() > max_control + 1
  if tokens.len() > MAX_TOKENS {
    fail .BadToken("header token count out of range")
  }

  Ok({kind: kind, tokens: tokens, header: b"", payload: b"", consumed: line.len() + 2})
}

# Where the line that ends at the LF at `at` ends without its line ending.
pure line_end(buf: Bytes, at: Int) -> Int {
  if at > 0 and buf.byte_at(at - 1) == 13 { at - 1 } else { at }
}

## Parses one frame from `buf`. Returns null when more bytes are needed,
## Err on malformed input, Ok(Frame) with `consumed` bytes used. So a buffer
## that needs more bytes is never longer than one header line and one payload,
## and a caller that parses before it reads again has a bounded buffer.
## As in nats-server a line may end with LF alone, a payload may not.
## A broker passes `from_client`: a line may then be no longer than MAX_CONTROL,
## and MSG and HMSG are lines like any other, for the caller to refuse.
export pure parse_frame(buf: Bytes, from_client = false, max_payload = MAX_PAYLOAD) -> Result[Frame?, FrameError] {
  guard let at = buf.find(b"\n") else {
    # One more byte can be the CR of a line that still fits.
    fail .TooLong() when buf.len() > MAX_HEADER + 1
    return Ok(null)
  }
  let line = parse_header(buf[..line_end(buf, at)], if from_client { MAX_CONTROL } else { MAX_HEADER })?
  let start = at + 1
  let kind = if from_client and (line.kind == "MSG" or line.kind == "HMSG") { "" } else { line.kind }
  match kind {
    "PUB" | "MSG" | "HPUB" | "HMSG" => {
      fail .Unknown() when line.tokens.len() == 1
      let with_header = kind == "HPUB" or kind == "HMSG"
      let fewest = match kind {
        "PUB" => 3,
        "HMSG" => 5,
        else => 4,
      }
      guard line.tokens.len() >= fewest else {
        fail .BadToken(f"{line.kind} needs a subject and sizes")
      }

      let size = parse_size(line.tokens[-1])
      let split = if with_header { parse_size(line.tokens[-2]) } else { 0 }
      fail .BadSize("non-decimal size") when size < 0 or split < 0
      fail .BadSize("header size larger than the total size") when split > size
      fail .TooBig() when size > max_payload
      let end = start + size
      return Ok(null) when buf.len() < end + 2
      if buf.byte_at(end) != 13 or buf.byte_at(end + 1) != 10 { fail .Unknown() }
      Ok(
        {
          kind: line.kind,
          tokens: line.tokens,
          header: buf[start..start + split],
          payload: buf[start + split..end],
          consumed: end + 2,
        },
      )
    }
    else => Ok({...line, consumed: start})
  }
}

## Builds a CRLF-terminated command line from tokens.
export pure encode_line(tokens: List[Str]) -> Bytes {
  var mut = ""
  for item in (tokens |> enumerate() |> collect()) {
    if item.index > 0 { mut = mut + " " }
    mut = mut + item.value
  }

  bytes.from_text(mut + "\r\n")
}

## Builds a PUB frame: `PUB <subject> [<reply-to>] <size>\r\n<payload>\r\n`.
export pure encode_pub(subject: Str, reply_to: Str?, payload: Bytes) -> Bytes {
  let tokens: List[Str] = if reply_to == null {
    ["PUB", subject, f"{payload.len()}"]
  } else {
    ["PUB", subject, reply_to, f"{payload.len()}"]
  }
  bytes.concat([encode_line(tokens), payload, b"\r\n"])
}

## Builds an HPUB frame. Its two sizes count the header block alone and the
## header block with the payload.
export pure encode_hpub(subject: Str, reply_to: Str?, header: Bytes, payload: Bytes) -> Bytes {
  let sizes = [f"{header.len()}", f"{header.len() + payload.len()}"]
  let head = if reply_to == null { ["HPUB", subject] } else { ["HPUB", subject, reply_to] }
  bytes.concat([encode_line(head + sizes), header, payload, b"\r\n"])
}

## Builds what a subscription gets for one PUB or HPUB frame. A subscriber
## without headers gets the payload alone. Sizes stay as the publisher wrote
## them, as in nats-server.
export pure encode_delivery(message: Frame, sid: Str, headers: Bool) -> Bytes {
  let count = message.tokens.len()
  let subject = message.tokens[1]
  if message.kind == "HPUB" {
    let reply = if count == 5 { message.tokens[2] + " " } else { "" }
    if message.header.is_empty() {
      return bytes.concat(
        [bytes.from_text(f"MSG {subject} {sid} {reply}{message.tokens[-1]}\r\n"), message.payload, b"\r\n"],
      )
    }

    if headers {
      return bytes.concat(
        [
          bytes.from_text(f"HMSG {subject} {sid} {reply}{message.tokens[-2]} {message.tokens[-1]}\r\n"),
          message.header,
          message.payload,
          b"\r\n",
        ],
      )
    }

    return bytes.concat(
      [bytes.from_text(f"MSG {subject} {sid} {reply}{message.payload.len()}\r\n"), message.payload, b"\r\n"],
    )
  }

  let reply = if count == 4 { message.tokens[2] + " " } else { "" }
  bytes.concat([bytes.from_text(f"MSG {subject} {sid} {reply}{message.tokens[-1]}\r\n"), message.payload, b"\r\n"])
}

## The answer to a request that no subscription matches.
export pure encode_no_responders(reply_to: Str, sid: Str, subject: Str) -> Bytes {
  let header = f"NATS/1.0 503\r\nNats-Subject: {subject}\r\n\r\n"
  bytes.from_text(f"HMSG {reply_to} {sid} {header.byte_len()} {header.byte_len()}\r\n{header}\r\n")
}

## Whether a message is the server's answer to a request that nobody hears.
export pure no_responders(header: Bytes, payload: Bytes) -> Bool {
  payload.is_empty() and header.len() >= 12 and header[..12] == b"NATS/1.0 503"
}
