##! Outgoing queue: order, partial sends, limits and the send progress it relies on.
use outbox

const LIMITS = outbox.Limits(bytes: 100, frames: 3, stall_ns: 50)

## Sends the whole queue `step` bytes at a time and returns what went out.
pure drain(queued: outbox.Outbox, step: Int) -> Bytes {
  var box = outbox.seal(queued)
  let out: List[Bytes] = collect {
    while box.bytes > 0 {
      let data = outbox.head(box)
      let sent = if data.len() < step { data.len() } else { step }
      yield data[..sent]
      box = outbox.advance(box, sent, 0)
    }
  }

  assert box.frames == 0 and box.blocks.is_empty()
  bytes.concat(out)
}

pure filled(count: Int) -> outbox.Outbox {
  var box = outbox.empty()
  for i in range(count) { box = outbox.push(box, bytes.from_text(f"<{i}>"), 1, 0) }
  box
}

test partial_sends_keep_every_byte_in_order {
  let count = 9000
  let want = bytes.concat([bytes.from_text(f"<{i}>") for i in range(count)])
  let box = filled(count)
  assert want.len() > outbox.SMALL_BLOCK * 2
  assert box.bytes == want.len() and box.frames == count
  for step in [7, 1000, 1000000] { assert drain(box, step) == want }
}

# A push costs time proportional to the number of blocks.
test a_long_queue_stays_a_short_list {
  let frame = b"z".repeat(10000)?
  var box = outbox.empty()
  for _ in range(2000) { box = outbox.push(box, frame, 1, 0) }
  assert box.bytes == 20000000 and box.frames == 2000
  assert box.blocks.len() <= 20, f"{box.blocks.len()}"
  for block in box.blocks { assert block.data.len() <= outbox.LARGE_BLOCK }
}

test a_large_frame_is_offered_in_chunks {
  let big = bytes.concat([b"0123456789abcdef" for _ in range(outbox.CHUNK / 16 + 1)])
  let box = outbox.seal(outbox.push(filled(1), big, 1, 0))
  assert outbox.head(box).len() == outbox.CHUNK
  let rest = outbox.advance(box, outbox.CHUNK, 9)
  assert rest.bytes == box.bytes - outbox.CHUNK and rest.frames == 2 and rest.progress_at == 9
  assert drain(box, outbox.CHUNK) == bytes.concat([b"<0>", big])
}

test limits_count_bytes_and_messages {
  assert ! outbox.over(outbox.push(outbox.empty(), bytes.concat([b"x" for _ in range(100)]), 1, 0), LIMITS)
  assert outbox.over(outbox.push(outbox.empty(), bytes.concat([b"x" for _ in range(101)]), 1, 0), LIMITS)
  assert ! outbox.over(filled(3), LIMITS)
  assert outbox.over(filled(4), LIMITS)
  # Protocol replies count as bytes only.
  assert outbox.push(filled(3), b"PONG\r\n", 0, 0).frames == 3
}

test only_a_peer_that_takes_nothing_stalls {
  let box = outbox.seal(outbox.push(outbox.push(outbox.empty(), b"abc", 1, 10), b"def", 1, 40))
  assert ! outbox.stalled(box, LIMITS, 59)
  assert outbox.stalled(box, LIMITS, 60)
  assert ! outbox.stalled(outbox.advance(box, 1, 59), LIMITS, 60)
  assert ! outbox.stalled(outbox.advance(box, 0, 59), LIMITS, 0)
  assert ! outbox.stalled(outbox.advance(box, 6, 59), LIMITS, 1000)
}

test sent_prefix_accepts_one_exact_wording {
  assert outbox.sent_prefix("send: sent 0 of 10 bytes", 10) == 0
  assert outbox.sent_prefix("send: sent 9 of 10 bytes", 10) == 9
  for message in [
    "send: sent 10 of 10 bytes",
    "send: sent 3 of 11 bytes",
    "send: sent -1 of 10 bytes",
    "send: sent some of 10 bytes",
    "send: wrote 3 of 10 bytes",
    "send: sent 3 of 10 bytes early",
    "timed out",
    "",
  ] {
    assert outbox.sent_prefix(message, 10) == null, message
  }
}

# The runtime reports a partial send only in the text of its error. This fails
# if a release changes that text or counts wrongly.
test a_timed_out_send_reports_exactly_what_the_peer_gets {
  let listener = net.listen("127.0.0.1", 0)?
  let peer = net.connect("127.0.0.1", listener.port)?
  let conn = listener.accept(timeout: 2 * 1s)?
  let data = bytes.concat([bytes.pack_le(i, 4)? for i in range(65536)])
  var sent = 0
  var part = data.len()
  while part == data.len() {
    match conn.send(data, timeout: 0 * 1ms) {
      Ok(_) => {}
      Err(.Timeout as failure) => part = outbox.sent_prefix(failure.message, data.len()) ?? -1
      Err(failure) => fail failure.message
    }

    assert part >= 0
    sent += part
    assert sent < 256 * 1048576
  }

  let _ = conn.close()?
  var received = 0
  loop {
    let got = peer.recv(1048576, timeout: 2 * 1s)?
    break when got.is_empty()
    received += got.len()
  }

  assert received == sent
  let _ = peer.close()?
  let _ = listener.close()
}
