use change
use document

pure uleb_bytes(value: Int) -> Result[Bytes, Error] {
  var out = []
  var v = value
  loop {
    guard v >= 128 else {
      out += [v]
      break
    }

    out += [v.bit_and(127) + 128]
    v = v / 128
  }

  bytes.from_ints(out)
}

pure hex_digit(byte: Int) -> Int {
  if byte >= 97 {
    byte - 87
  } else {
    byte - 48
  }
}

pure checksum_bytes(hex: Str) -> Result[Bytes, Error] {
  let digits: List[Int] = collect {
    var i = 0
    while i < 4 {
      let high = hex_digit(hex.byte_at(i * 2) ?? 0)
      let low = hex_digit(hex.byte_at(i * 2 + 1) ?? 0)
      yield high * 16 + low
      i = i + 1
    }
  }
  bytes.from_ints(digits)
}

pure rechunk(body: Bytes) -> Result[Bytes, Error] {
  let type_and_length = bytes.concat([bytes.from_ints([1])?, uleb_bytes(body.len())?])
  let digest = bytes.concat([type_and_length, body]).sha256().hex()
  let checksum = checksum_bytes(digest)?
  let magic = bytes.from_ints([133, 111, 74, 131])?
  Ok(bytes.concat([magic, checksum, type_and_length, body]))
}

pure body_of(chunk: Bytes) -> Result[Bytes, Error] {
  var place = 1
  var length = 0
  var pos = 9
  loop {
    let value = chunk.byte_at(pos)
    return Err(error.failure("truncated fixture header")) when value == null
    length = length + value.bit_and(127) * place
    pos = pos + 1
    break when value.bit_and(128) == 0
    place = place * 128
  }

  Ok(chunk.slice(pos, length))
}

pure replace_byte(data: Bytes, index: Int, value: Int) -> Result[Bytes, Error] {
  if index < 0 or index >= data.len() {
    return Err(error.failure("byte offset out of range"))
  }

  Ok(bytes.concat([data.slice(0, index), bytes.from_ints([value])?, data.slice(index + 1, data.len() - index - 1)]))
}

pure replace_range(data: Bytes, offset: Int, length: Int, replacement: Bytes) -> Result[Bytes, Error] {
  if offset < 0 or length < 0 or offset + length > data.len() {
    return Err(error.failure("range out of bounds"))
  }

  Ok(bytes.concat([data.slice(0, offset), replacement, data.slice(offset + length, data.len() - offset - length)]))
}

test import_single_reference_changes { |ctx|
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let second = (ctx.core_dir / p"fixtures/changes/single_second.bin").read_bytes()?
  let decoded = change.decode(first)?
  assert decoded.key == "x"
  assert decoded.writes.len() == 1
  let write = decoded.writes[0]
  assert write.actor == 1
  assert write.counter == 1
  assert write.value == "first"
  assert write.predecessors == []
  let second_decoded = change.decode(second)?
  let doc = change.import_changes(document.empty(), [first, second])?
  assert doc.writes.len() == 2
  assert document.conflicts(doc).len() == 2
  assert document.winner(doc) == second_decoded.writes[0]
  let reversed = change.import_changes(document.empty(), [second, first])?
  assert document.conflicts(reversed).len() == 2
  assert document.winner(reversed) == second_decoded.writes[0]
}

test import_competing_branches { |ctx|
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let second = (ctx.core_dir / p"fixtures/changes/single_second.bin").read_bytes()?
  let left = (ctx.core_dir / p"fixtures/changes/branch_left.bin").read_bytes()?
  let right = (ctx.core_dir / p"fixtures/changes/branch_right.bin").read_bytes()?
  let resolved = (ctx.core_dir / p"fixtures/changes/resolved.bin").read_bytes()?
  let left_write = change.decode(left)?.writes[0]
  assert left_write.predecessors == [document.Id(actor: 1, counter: 1)]
  let right_write = change.decode(right)?.writes[0]
  assert right_write.predecessors == [document.Id(actor: 2, counter: 1)]
  let resolved_write = change.decode(resolved)?.writes[0]
  assert resolved_write.actor == 3
  assert resolved_write.counter == 3
  assert resolved_write.value == "resolved"
  assert resolved_write.predecessors == [document.Id(actor: 1, counter: 2), document.Id(actor: 2, counter: 2)]
  let order_a = change.import_changes(document.empty(), [first, left, second, right])?
  let order_b = change.import_changes(document.empty(), [second, right, first, left])?
  for doc in [order_a, order_b] {
    let visible = document.conflicts(doc)
    assert visible.len() == 2
    assert left_write in visible
    assert right_write in visible
    assert document.winner(doc) == right_write
  }

  assert change.import_change(document.empty(), resolved) is Err(_)
  let final_a = change.import_change(order_a, resolved)?
  let final_b = change.import_change(order_b, resolved)?
  for doc in [final_a, final_b] {
    assert document.conflicts(doc) == [resolved_write]
    assert document.winner(doc) == resolved_write
  }

  let replayed = change.import_change(order_a, left)?
  assert replayed == order_a
  let replay_all = change.import_changes(document.empty(), [first, left, second, right, left])?
  assert document.conflicts(replay_all) == document.conflicts(order_a)
}

test import_multi_operation_and_empty_string { |ctx|
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let multi = (ctx.core_dir / p"fixtures/changes/multi.bin").read_bytes()?
  let blank = (ctx.core_dir / p"fixtures/changes/blank.bin").read_bytes()?
  let decoded = change.decode(multi)?
  assert decoded.writes.len() == 2
  assert decoded.writes[0] == document.Write(
    actor: 1,
    counter: 2,
    value: "b",
    predecessors: [document.Id(actor: 1, counter: 1)],
  )
  assert decoded.writes[1] == document.Write(
    actor: 1,
    counter: 3,
    value: "c",
    predecessors: [document.Id(actor: 1, counter: 2)],
  )
  let doc = change.import_change(change.import_change(document.empty(), first)?, multi)?
  assert document.conflicts(doc) == [decoded.writes[1]]
  assert document.winner(doc) == decoded.writes[1]
  let blank_decoded = change.decode(blank)?
  assert blank_decoded.writes.len() == 1
  assert blank_decoded.writes[0].actor == 1
  assert blank_decoded.writes[0].counter == 1
  assert blank_decoded.writes[0].value == ""
  assert blank_decoded.writes[0].value.is_empty()
  let blank_doc = change.import_change(document.empty(), blank)?
  assert document.conflicts(blank_doc) == [blank_decoded.writes[0]]
  assert document.winner(blank_doc) == blank_decoded.writes[0]
}

test reject_non_scalar_text_change { |ctx|
  let text = (ctx.core_dir / p"fixtures/changes/text.bin").read_bytes()?
  assert change.decode(text) is Err(_)
  assert change.import_change(document.empty(), text) is Err(_)
}

test reject_malformed_changes { |ctx|
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let body = body_of(first)?
  assert change.decode(rechunk(body)?)? == change.decode(first)?
  assert change.decode(bytes.from_text("")) is Err(_)
  assert change.decode(first[..8]) is Err(_)
  assert change.decode(bytes.concat([first, bytes.from_ints([0])?])) is Err(_)
  assert change.decode(replace_byte(first, 0, 132)?) is Err(_)
  assert change.decode(replace_byte(first, 8, 0)?) is Err(_)
  assert change.decode(replace_byte(first, 4, ((first.byte_at(4) ?? 0) + 1) % 256)?) is Err(_)
  assert change.decode(rechunk(replace_byte(body, 1, 0)?)?) is Err(_)
  assert change.decode(rechunk(replace_byte(body, 1, 2)?)?) is Err(_)
  let raw_at = body.find(bytes.from_text("first"))
  assert raw_at != null
  let value_offset = raw_at
  assert change.decode(rechunk(replace_byte(body, value_offset - 1, 85)?)?) is Err(_)
  assert change.decode(rechunk(replace_byte(body, value_offset, 255)?)?) is Err(_)
  let metadata = bytes.from_ints([21, 3, 52, 1])?
  let metadata_at = body.find(metadata)
  assert metadata_at != null
  let column_offset = metadata_at
  assert change.decode(rechunk(replace_byte(body, column_offset, 29)?)?) is Err(_)
  let reordered = bytes.from_ints([52, 1, 21, 3])?
  assert change.decode(rechunk(replace_range(body, column_offset, 4, reordered)?)?) is Err(_)
  let short_body = body.slice(0, body.len() - 1)
  assert change.decode(rechunk(short_body)?) is Err(_)
}
