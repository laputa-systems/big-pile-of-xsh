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
export error FrameError = TooLong | BadToken(message: Str) | BadSize(message: Str)

## One parsed header (no payload yet, or payload already attached).
export type Frame = {kind: Str, tokens: List[Str], payload: Bytes, consumed: Int}

## Returns the bytes up to the first CRLF, or null when incomplete.
export pure split_line(buf: Bytes) -> Frame? {
  let idx = buf.find(b"\r\n")
  if idx == null { return null }
  let at = idx ?? 0
  {kind: "", tokens: [], payload: b"", consumed: at}
}

## Parses one header line (without CRLF) into tokens.
export pure parse_header(line: Bytes) -> Result[Frame, FrameError] {
  if line.len() > MAX_HEADER { return Err(.TooLong()) }
  if line.is_empty() { return Err(.BadToken(message: "empty header line")) }
  let text = match line.utf8() {
    Ok(t) => t,
    else => "",
  }
  if text.is_empty() {
    return Err(.BadToken(message: "header is not valid UTF-8"))
  }

  let tokens = text.split(" ")
  if tokens.len() == 0 or tokens.len() > MAX_TOKENS {
    return Err(.BadToken(message: "header token count out of range"))
  }

  for token in tokens {
    if token.is_empty() {
      return Err(.BadToken(message: "empty token in header line"))
    }
  }

  Ok({kind: tokens[0], tokens: tokens, payload: b"", consumed: line.len() + 2})
}

# Parses one frame from `buf`. Returns null when more bytes are needed,
## Err on malformed input, Ok(Frame) with `consumed` bytes used.
export pure parse_frame(buf: Bytes) -> Result[Frame?, FrameError] {
  let idx = buf.find(b"\r\n")
  if idx == null { return Ok(null) }
  let at = idx ?? 0
  let header = parse_header(buf.slice(0, at))?
  let rest = buf[at + 2..]
  match header.kind {
    "PUB" | "MSG" | "HPUB" | "HMSG" => {
      if header.tokens.len() < 3 {
        return Err(.BadToken(message: "PUB/MSG header needs subject and size"))
      }

      let size = match header.tokens[header.tokens.len() - 1].parse_int_decimal() {
        Ok(n) => n,
        else => -1,
      }
      if size < 0 { return Err(.BadSize(message: "non-decimal payload size")) }
      if size > MAX_PAYLOAD {
        return Err(.BadSize(message: "payload size out of bounds"))
      }

      if rest.len() < size + 2 { return Ok(null) }
      let tail = rest[size..]
      if tail.len() < 2 or tail.byte_at(0) != 13 or tail.byte_at(1) != 10 {
        return Err(.BadSize(message: "payload not followed by CRLF"))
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
    ["PUB", subject, reply_to ?? "", f"{payload.len()}"]
  }
  bytes.concat([encode_line(tokens), payload, b"\r\n"])
}

## Builds a MSG frame: `MSG <subject> <sid> [<reply-to>] <size>\r\n<payload>\r\n`.
export pure encode_msg(subject: Str, sid: Int, reply_to: Str?, payload: Bytes) -> Bytes {
  let tokens: List[Str] = if reply_to == null {
    ["MSG", subject, f"{sid}", f"{payload.len()}"]
  } else {
    ["MSG", subject, f"{sid}", reply_to ?? "", f"{payload.len()}"]
  }
  bytes.concat([encode_line(tokens), payload, b"\r\n"])
}
