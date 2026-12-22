##! Native tests for the xnats frame parser (pure, spec-derived vectors).
##
## Vectors are hand-built from the NATS protocol reference
## (https://docs.nats.io/reference/reference-protocols/nats-protocol):
## PUB/MSG carry a declared byte count; a frame is only complete when the
## header CRLF, payload bytes, and trailing CRLF are all present.
use frame

test parse_pub_frame {
  let parsed = frame.parse_frame(b"PUB foo 5\r\nhello\r\n")?
  if parsed == null { test.fail("expected complete frame") }
  let fr = parsed ?? {kind: "", tokens: [], payload: b"", consumed: 0}
  assert fr.kind == "PUB"
  assert fr.tokens[1] == "foo"
  assert fr.tokens[2] == "5"
  assert fr.payload == b"hello"
  assert fr.consumed == 18
}

test parse_pub_with_reply_to {
  let parsed = frame.parse_frame(b"PUB help _INBOX.abc 5\r\nhello\r\n")?
  if parsed == null { test.fail("expected complete frame") }
  let fr = parsed ?? {kind: "", tokens: [], payload: b"", consumed: 0}
  assert fr.kind == "PUB"
  assert fr.tokens.len() == 4
  assert fr.tokens[1] == "help"
  assert fr.tokens[2] == "_INBOX.abc"
  assert fr.tokens[3] == "5"
}

test parse_msg_frame {
  let parsed = frame.parse_frame(b"MSG foo 7 _INBOX.1 2\r\nhi\r\n")?
  if parsed == null { test.fail("expected complete frame") }
  let fr = parsed ?? {kind: "", tokens: [], payload: b"", consumed: 0}
  assert fr.kind == "MSG"
  assert fr.tokens[2] == "7"
  assert fr.tokens[3] == "_INBOX.1"
  assert fr.payload == b"hi"
}

test incomplete_payload_is_null {
  let parsed = frame.parse_frame(b"PUB foo 5\r\nhel")?
  assert parsed == null
}

test incomplete_header_is_null {
  let parsed = frame.parse_frame(b"PUB foo 5")?
  assert parsed == null
}

test bad_size_is_error {
  let parsed = frame.parse_frame(b"PUB foo xx\r\nhello\r\n")
  match parsed {
    Ok(_) => test.fail("expected BadSize error")
    Err(_) => {}
  }
}

test oversized_payload_is_error {
  let parsed = frame.parse_frame(b"PUB foo 99999999\r\nhello\r\n")
  match parsed {
    Ok(_) => test.fail("expected BadSize error for oversized payload")
    Err(_) => {}
  }
}

test payload_without_crlf_is_error {
  let parsed = frame.parse_frame(b"PUB foo 5\r\nhelloXX")
  match parsed {
    Ok(_) => test.fail("expected BadSize error for missing CRLF")
    Err(_) => {}
  }
}

test ping_frame {
  let parsed = frame.parse_frame(b"PING\r\n")?
  if parsed == null { test.fail("expected PING frame") }
  let fr = parsed ?? {kind: "", tokens: [], payload: b"", consumed: 0}
  assert fr.kind == "PING"
  assert fr.consumed == 6
}

test encode_pub_roundtrip {
  let enc = frame.encode_pub("foo", null, b"hello")
  assert enc == b"PUB foo 5\r\nhello\r\n"
  let enc2 = frame.encode_pub("help", "_INBOX.1", b"hi")
  assert enc2 == b"PUB help _INBOX.1 2\r\nhi\r\n"
}

test encode_msg_roundtrip {
  let enc = frame.encode_msg("foo", 7, "_INBOX.1", b"hi")
  assert enc == b"MSG foo 7 _INBOX.1 2\r\nhi\r\n"
  let enc2 = frame.encode_msg("foo", 3, null, b"")
  assert enc2 == b"MSG foo 3 0\r\n\r\n"
}

test binary_payload_preserved {
  let payload = b"\0\xff\0\xfe"
  let enc = frame.encode_pub("bin", null, payload)
  let parsed = frame.parse_frame(enc)?
  if parsed == null { test.fail("expected frame") }
  let fr = parsed ?? {kind: "", tokens: [], payload: b"", consumed: 0}
  assert fr.payload == payload
}

test two_frames_in_one_buffer {
  let buf = bytes.concat([b"PING\r\n", b"PUB foo 5\r\nhello\r\n"])
  let first = frame.parse_frame(buf)?
  if first == null { test.fail("expected first frame") }
  let f1 = first ?? {kind: "", tokens: [], payload: b"", consumed: 0}
  assert f1.kind == "PING"
  let second = frame.parse_frame(buf[f1.consumed..])?
  if second == null { test.fail("expected second frame") }
  let f2 = second ?? {kind: "", tokens: [], payload: b"", consumed: 0}
  assert f2.kind == "PUB"
  assert f2.payload == b"hello"
}

test split_needs_complete_crlf {
  assert frame.split_line(b"PING\r") == null
  let line = frame.split_line(b"PING\r\nPONG\r\n")
  if let header = line {
    assert header.consumed == 4
  } else {
    test.fail("missing CRLF")
  }
}

# Without these two limits a peer could make a buffer grow for ever.
test an_incomplete_frame_has_a_bounded_length {
  let line = b"A".repeat(frame.MAX_HEADER)?
  assert frame.parse_frame(line)? == null
  assert frame.parse_frame(bytes.concat([line, b"\r"]))? == null
  assert frame.parse_frame(bytes.concat([line, b"\r\n"])) is Ok(_)
  assert frame.parse_frame(bytes.concat([line, b"A\r"])) is Err(.TooLong)
  assert frame.parse_frame(bytes.concat([line, b"A\r\n"])) is Err(.TooLong)
}
