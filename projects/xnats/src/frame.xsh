##! NATS protocol framing: pure line parser and frame encoders.
# Wire format (https://docs.nats.io/reference/reference-protocols/nats-protocol):
# text commands are CRLF-terminated lines; `PUB`/`MSG`/`HPUB`/`HMSG` carry a
# payload after a blank line, delimited by the declared byte count. A
# connection input is a byte stream: frames may be split across `recv` calls
# or coalesced. The parser below is incremental and bounded: it works on a
# caller-owned buffer, consumes only complete frames, and rejects oversized
# headers / payloads before allocating for them.

## Maximum header line length in bytes (command line plus CONNECT JSON).
export const MAX_HEADER = 65536

## Maximum declared payload in bytes for one PUB/MSG frame.
export const MAX_PAYLOAD = 1048576

## Maximum number of tokens in one header line.
export const MAX_TOKENS = 8

## Parse failure for one header line or payload header.
export error FrameError = TooLong | TooBig | BadToken(message: Str) | BadSize(message: Str)

## One parsed header (no payload yet, or payload already attached).
export type Frame = {kind: Str, tokens: List[Str], payload: Bytes, consumed: Int}

## Returns the bytes up to the first CRLF, or null when incomplete.
export pure split_line(buf: Bytes) -> Frame? {
  let idx = buf.find(b"\r\n")
  guard let at = idx else {
    return null
  }
  {kind: "", tokens: [], payload: b"", consumed: at}
}

## Parses a size as nats-server does: one to nine decimal digits, with leading
## zeros allowed. Anything else gives -1.
export pure parse_size(token: Str) -> Int {
  let length = token.byte_len()
  return -1 when length < 1 or length > 9
  var i = 0
  var value = 0
  while i < length {
    let code = token.byte_at(i) ?? -1
    return -1 when code < 48 or code > 57
    value = value * 10 + (code - 48)
    i = i + 1
  }

  value
}

## Parses one header line (without CRLF) into tokens. The operation may be in
## any case and `kind` has it in upper case. CONNECT, INFO and -ERR have one
## argument, the rest of the line, and none when nothing follows.
export pure parse_header(line: Bytes) -> Result[Frame, FrameError] {
  fail .TooLong() when line.len() > MAX_HEADER
  fail .BadToken("empty header line") when line.is_empty()
  fail .BadToken("header starts with a space") when line.byte_at(0) == 32 or line.byte_at(0) == 9
  let text = if let Ok(t) = line.utf8() { t } else { "" }
  fail .BadToken("header is not valid UTF-8") when text.is_empty()

  let tokens = [token for token in text.replace("\t", with: " ").split(" ") if ! token.is_empty()]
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
        payload: b"",
        consumed: line.len() + 2,
      },
    )
  }

  if tokens.is_empty() or tokens.len() > MAX_TOKENS {
    fail .BadToken("header token count out of range")
  }

  Ok({kind: kind, tokens: tokens, payload: b"", consumed: line.len() + 2})
}

# Parses one frame from `buf`. Returns null when more bytes are needed,
## Err on malformed input, Ok(Frame) with `consumed` bytes used. So a buffer
## that needs more bytes is never longer than one header line and one payload,
## and a caller that parses before it reads again has a bounded buffer.
export pure parse_frame(buf: Bytes) -> Result[Frame?, FrameError] {
  let idx = buf.find(b"\r\n")
  guard let at = idx else {
    # One more byte can be the CR of a line that still fits.
    fail .TooLong() when buf.len() > MAX_HEADER + 1
    return Ok(null)
  }
  let header = parse_header(buf.slice(0, at))?
  let rest = buf[at + 2..]
  match header.kind {
    "PUB" | "MSG" | "HPUB" | "HMSG" => {
      guard header.tokens.len() >= 3 else {
        fail .BadToken("PUB/MSG header needs subject and size")
      }

      let size = parse_size(header.tokens[-1])
      fail .BadSize("non-decimal payload size") when size < 0
      fail .TooBig() when size > MAX_PAYLOAD

      return Ok(null) when rest.len() < size + 2
      let tail = rest[size..]
      if tail.len() < 2 or tail.byte_at(0) != 13 or tail.byte_at(1) != 10 {
        fail .BadSize("payload not followed by CRLF")
      }

      Ok({kind: header.kind, tokens: header.tokens, payload: rest.slice(0, size), consumed: header.consumed + size + 2})
    }
    else => Ok({kind: header.kind, tokens: header.tokens, payload: b"", consumed: header.consumed})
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

## Builds a MSG frame: `MSG <subject> <sid> [<reply-to>] <size>\r\n<payload>\r\n`.
export pure encode_msg(subject: Str, sid: Int, reply_to: Str?, payload: Bytes) -> Bytes {
  let tokens: List[Str] = if reply_to == null {
    ["MSG", subject, f"{sid}", f"{payload.len()}"]
  } else {
    ["MSG", subject, f"{sid}", reply_to, f"{payload.len()}"]
  }
  bytes.concat([encode_line(tokens), payload, b"\r\n"])
}
