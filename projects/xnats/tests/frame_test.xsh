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
  let fr = parsed ?? {kind: "", tokens: [], header: b"", payload: b"", consumed: 0}
  assert fr.kind == "PUB"
  assert fr.tokens[1] == "foo"
  assert fr.tokens[2] == "5"
  assert fr.payload == b"hello"
  assert fr.consumed == 18
}

test parse_pub_with_reply_to {
  let parsed = frame.parse_frame(b"PUB help _INBOX.abc 5\r\nhello\r\n")?
  if parsed == null { test.fail("expected complete frame") }
  let fr = parsed ?? {kind: "", tokens: [], header: b"", payload: b"", consumed: 0}
  assert fr.kind == "PUB"
  assert fr.tokens.len() == 4
  assert fr.tokens[1] == "help"
  assert fr.tokens[2] == "_INBOX.abc"
  assert fr.tokens[3] == "5"
}

test parse_msg_frame {
  let parsed = frame.parse_frame(b"MSG foo 7 _INBOX.1 2\r\nhi\r\n")?
  if parsed == null { test.fail("expected complete frame") }
  let fr = parsed ?? {kind: "", tokens: [], header: b"", payload: b"", consumed: 0}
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

test a_caller_may_set_the_payload_limit {
  assert frame.parse_frame(b"MSG a 1 4\r\nabcd\r\n", max_payload: 3) is Err(_)
  let whole = frame.parse_frame(b"MSG a 1 3\r\nabc\r\n", max_payload: 3)?
  assert whole?.payload == b"abc"
  assert frame.parse_frame(b"MSG a 1 1048577\r\n") is Err(_)
  assert frame.parse_frame(b"MSG a 1 1048577\r\n", max_payload: 1048577)? == null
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
  let fr = parsed ?? {kind: "", tokens: [], header: b"", payload: b"", consumed: 0}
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
  let sent = frame.parse_frame(frame.encode_pub("foo", "_INBOX.1", b"hi"))? ?? {
    kind: "",
    tokens: [],
    header: b"",
    payload: b"",
    consumed: 0,
  }
  let enc = frame.encode_delivery(sent, "7", true)
  assert enc == b"MSG foo 7 _INBOX.1 2\r\nhi\r\n"
  let bare = frame.parse_frame(frame.encode_pub("foo", null, b""))? ?? {
    kind: "",
    tokens: [],
    header: b"",
    payload: b"",
    consumed: 0,
  }
  let enc2 = frame.encode_delivery(bare, "3", true)
  assert enc2 == b"MSG foo 3 0\r\n\r\n"
}

test binary_payload_preserved {
  let payload = b"\0\xff\0\xfe"
  let enc = frame.encode_pub("bin", null, payload)
  let parsed = frame.parse_frame(enc)?
  if parsed == null { test.fail("expected frame") }
  let fr = parsed ?? {kind: "", tokens: [], header: b"", payload: b"", consumed: 0}
  assert fr.payload == payload
}

test two_frames_in_one_buffer {
  let buf = bytes.concat([b"PING\r\n", b"PUB foo 5\r\nhello\r\n"])
  let first = frame.parse_frame(buf)?
  if first == null { test.fail("expected first frame") }
  let f1 = first ?? {kind: "", tokens: [], header: b"", payload: b"", consumed: 0}
  assert f1.kind == "PING"
  let second = frame.parse_frame(buf[f1.consumed..])?
  if second == null { test.fail("expected second frame") }
  let f2 = second ?? {kind: "", tokens: [], header: b"", payload: b"", consumed: 0}
  assert f2.kind == "PUB"
  assert f2.payload == b"hello"
}

test split_needs_complete_crlf {
  assert frame.parse_frame(b"PING")? == null
  assert frame.parse_frame(b"PING\r")? == null
  let line = frame.parse_frame(b"PING\r\nPONG\r\n")?
  if line == null { test.fail("missing CRLF") } else { assert line.consumed == 6 }
}

test free_text_after_the_operation_stays_whole {
  let parsed = frame.parse_frame(b"connect  {\"a\": 1, \"b c\":  2} \r\nPING\r\n")?
  let fr = parsed ?? {kind: "", tokens: [], header: b"", payload: b"", consumed: 0}
  assert fr.kind == "CONNECT"
  assert fr.tokens == ["CONNECT", "{\"a\": 1, \"b c\":  2}"]
  assert fr.consumed == 31
  for line in [b"CONNECT\r\n", b"CONNECT  \t\r\n"] {
    let bare = frame.parse_frame(line)? ?? {kind: "", tokens: [], header: b"", payload: b"", consumed: 0}
    assert bare.tokens == ["CONNECT"]
  }
}

test sizes_follow_parse_size {
  assert frame.parse_size("0") == 0
  assert frame.parse_size("007") == 7
  assert frame.parse_size("999999999") == 999999999
  for token in ["", "0000000001", "+1", "-1", "1_0", "1.0", "0x1", " 1", "١"] {
    assert frame.parse_size(token) == -1, token
  }

  assert frame.parse_frame(b"PUB a 1048577\r\n") is Err(.TooBig)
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

test a_header_frame_keeps_its_parts_apart {
  let block = b"NATS/1.0\r\nA: b\r\n\r\n"
  let sent = frame.encode_hpub("a", "r", block, b"\0\r\n")
  assert sent == b"HPUB a r 18 21\r\nNATS/1.0\r\nA: b\r\n\r\n\0\r\n\r\n"
  for cut in range(sent.len()) {
    assert frame.parse_frame(sent[..cut])? == null, f"{cut}"
  }

  let parsed = frame.parse_frame(sent)?
  if parsed == null {
    test.fail("no frame")
  } else {
    assert parsed.header == block and parsed.payload == b"\0\r\n"
    assert parsed.consumed == sent.len()
    assert frame.encode_delivery(parsed, "s", true) == b"HMSG a s r 18 21\r\nNATS/1.0\r\nA: b\r\n\r\n\0\r\n\r\n"
    assert frame.encode_delivery(parsed, "s", false) == b"MSG a s r 3\r\n\0\r\n\r\n"
  }
}

test what_only_a_server_sends_is_not_read_from_a_client {
  let sent = b"HMSG a 1 2 3\r\n"
  assert frame.parse_frame(sent)? == null
  let line = frame.parse_frame(sent, from_client: true)?
  if line == null { test.fail("still waiting for a payload") } else { assert line.kind == "HMSG" }
}

test header_sizes_have_to_fit {
  for line in [b"HPUB a 3 2", b"HPUB a -1 2", b"HPUB a 1", b"HPUB a 1 x", b"HMSG a 1 2"] {
    assert frame.parse_frame(bytes.concat([line, b"\r\nxx\r\n"])) is Err(_), line as Str
  }

  assert frame.parse_frame(b"HPUB a 1048577 1048577\r\n") is Err(.TooBig)
}
