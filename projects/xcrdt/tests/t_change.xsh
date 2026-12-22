use change
use document

pure scalar(decoded: change.Decoded) -> Result[change.ScalarEdits, Error] {
  if let .SetValues(edit) = decoded.operation {
    Ok(edit)
  } else {
    Err(error.failure("expected map writes"))
  }
}

pure inserted(decoded: change.Decoded) -> Result[change.ListEdits, Error] {
  if let .InsertValues(edit) = decoded.operation {
    Ok(edit)
  } else {
    Err(error.failure("expected list edits"))
  }
}

pure created(decoded: change.Decoded) -> Result[change.ListCreation, Error] {
  if let .MakeList(edit) = decoded.operation {
    Ok(edit)
  } else {
    Err(error.failure("expected list creation"))
  }
}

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
  assert scalar(decoded)?.key == "x"
  assert scalar(decoded)?.writes.len() == 1
  let write = scalar(decoded)?.writes[0]
  assert write.actor == 1
  assert write.counter == 1
  assert write.value == "first"
  assert write.predecessors == []
  assert decoded.actor == 1
  assert decoded.seq == 1
  assert decoded.dependencies == []
  assert decoded.hash == first.slice(8, first.len() - 8).sha256().hex()
  assert decoded.hash.byte_len() == 64
  let second_decoded = change.decode(second)?
  let empty = change.empty()
  let state = change.import_changes(empty, [first, second])?
  let doc = change.register(state, "x")
  assert doc.writes.len() == 2
  assert document.conflicts(doc).len() == 2
  assert document.winner(doc) == scalar(second_decoded)?.writes[0]
  assert change.register(state, "y").writes == []
  let reversed = change.import_changes(empty, [second, first])?
  let reversed_doc = change.register(reversed, "x")
  assert document.conflicts(reversed_doc).len() == 2
  assert document.winner(reversed_doc) == scalar(second_decoded)?.writes[0]
  let replayed = change.import_change(state, first)?
  assert change.register(replayed, "x") == doc
  assert replayed.changes.len() == state.changes.len()
  assert replayed.actor_seqs.len() == state.actor_seqs.len()
}

test import_competing_branches { |ctx|
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let second = (ctx.core_dir / p"fixtures/changes/single_second.bin").read_bytes()?
  let left = (ctx.core_dir / p"fixtures/changes/branch_left.bin").read_bytes()?
  let right = (ctx.core_dir / p"fixtures/changes/branch_right.bin").read_bytes()?
  let resolved = (ctx.core_dir / p"fixtures/changes/resolved.bin").read_bytes()?
  let first_decoded = change.decode(first)?
  let second_decoded = change.decode(second)?
  let left_decoded = change.decode(left)?
  let right_decoded = change.decode(right)?
  let left_write = scalar(left_decoded)?.writes[0]
  assert left_write.predecessors == [document.Id(actor: 1, counter: 1)]
  assert left_decoded.dependencies == [first_decoded.hash]
  assert left_decoded.seq == 2
  let right_write = scalar(right_decoded)?.writes[0]
  assert right_write.predecessors == [document.Id(actor: 2, counter: 1)]
  assert right_decoded.dependencies == [second_decoded.hash]
  assert right_decoded.seq == 2
  let resolved_decoded = change.decode(resolved)?
  let resolved_write = scalar(resolved_decoded)?.writes[0]
  assert resolved_write.actor == 3
  assert resolved_write.counter == 3
  assert resolved_write.value == "resolved"
  assert resolved_write.predecessors == [document.Id(actor: 1, counter: 2), document.Id(actor: 2, counter: 2)]
  assert resolved_decoded.dependencies.len() == 2
  assert left_decoded.hash in resolved_decoded.dependencies
  assert right_decoded.hash in resolved_decoded.dependencies
  let empty = change.empty()
  let order_a = change.import_changes(empty, [first, left, second, right])?
  let order_b = change.import_changes(empty, [second, right, first, left])?
  for state in [order_a, order_b] {
    let doc = change.register(state, "x")
    let visible = document.conflicts(doc)
    assert visible.len() == 2
    assert left_write in visible
    assert right_write in visible
    assert document.winner(doc) == right_write
  }

  assert change.import_change(empty, resolved) is Err(_)
  let final_a = change.import_change(order_a, resolved)?
  let final_b = change.import_change(order_b, resolved)?
  for state in [final_a, final_b] {
    let doc = change.register(state, "x")
    assert document.conflicts(doc) == [resolved_write]
    assert document.winner(doc) == resolved_write
  }

  let replayed = change.import_change(order_a, left)?
  assert change.register(replayed, "x") == change.register(order_a, "x")
  let replay_all = change.import_changes(empty, [first, left, second, right, left])?
  assert document.conflicts(change.register(replay_all, "x")) == document.conflicts(change.register(order_a, "x"))
}

test import_multi_operation_and_empty_string { |ctx|
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let multi = (ctx.core_dir / p"fixtures/changes/multi.bin").read_bytes()?
  let blank = (ctx.core_dir / p"fixtures/changes/blank.bin").read_bytes()?
  let branch_left = (ctx.core_dir / p"fixtures/changes/branch_left.bin").read_bytes()?
  let empty = change.empty()
  let decoded = change.decode(multi)?
  assert scalar(decoded)?.writes.len() == 2
  assert decoded.dependencies == [change.decode(first)?.hash]
  assert scalar(decoded)?.writes[0] == document.Write(
    actor: 1,
    counter: 2,
    value: "b",
    predecessors: [document.Id(actor: 1, counter: 1)],
  )
  assert scalar(decoded)?.writes[1] == document.Write(
    actor: 1,
    counter: 3,
    value: "c",
    predecessors: [document.Id(actor: 1, counter: 2)],
  )
  let state = change.import_change(change.import_change(empty, first)?, multi)?
  let doc = change.register(state, "x")
  assert document.conflicts(doc) == [scalar(decoded)?.writes[1]]
  assert document.winner(doc) == scalar(decoded)?.writes[1]
  let blank_decoded = change.decode(blank)?
  assert scalar(blank_decoded)?.writes.len() == 1
  assert scalar(blank_decoded)?.writes[0].actor == 1
  assert scalar(blank_decoded)?.writes[0].counter == 1
  assert scalar(blank_decoded)?.writes[0].value == ""
  assert scalar(blank_decoded)?.writes[0].value.is_empty()
  let blank_state = change.import_change(empty, blank)?
  let blank_doc = change.register(blank_state, "x")
  assert document.conflicts(blank_doc) == [scalar(blank_decoded)?.writes[0]]
  assert document.winner(blank_doc) == scalar(blank_decoded)?.writes[0]
  assert change.import_change(empty, branch_left) is Err(_)
  assert change.import_changes(empty, [blank, branch_left]) is Err(_)
  assert change.import_change(blank_state, branch_left) is Err(_)
  assert change.import_changes(empty, [first, blank]) is Err(_)
  assert change.import_changes(empty, [blank, first]) is Err(_)
}

test concurrent_writes_on_x_and_y_remain_separate { |ctx|
  let x_left = (ctx.core_dir / p"fixtures/changes/concurrent_x_left.bin").read_bytes()?
  let x_right = (ctx.core_dir / p"fixtures/changes/concurrent_x_right.bin").read_bytes()?
  let y_left = (ctx.core_dir / p"fixtures/changes/concurrent_y_left.bin").read_bytes()?
  let y_right = (ctx.core_dir / p"fixtures/changes/concurrent_y_right.bin").read_bytes()?
  let xl_decoded = change.decode(x_left)?
  let xr_decoded = change.decode(x_right)?
  let yl_decoded = change.decode(y_left)?
  let yr_decoded = change.decode(y_right)?
  assert scalar(xl_decoded)?.key == "x"
  assert scalar(xr_decoded)?.key == "x"
  assert scalar(yl_decoded)?.key == "y"
  assert scalar(yr_decoded)?.key == "y"
  assert xl_decoded.dependencies == []
  assert xr_decoded.dependencies == []
  assert yl_decoded.dependencies == []
  assert yr_decoded.dependencies == []
  let xl = scalar(xl_decoded)?.writes[0]
  let xr = scalar(xr_decoded)?.writes[0]
  let yl = scalar(yl_decoded)?.writes[0]
  let yr = scalar(yr_decoded)?.writes[0]
  let empty = change.empty()
  let forward = change.import_changes(empty, [x_left, y_left, x_right, y_right])?
  let backward = change.import_changes(empty, [y_right, x_right, y_left, x_left])?
  for state in [forward, backward] {
    assert state.registers.len() == 2
    let x_doc = change.register(state, "x")
    let y_doc = change.register(state, "y")
    assert x_doc.writes.len() == 2
    assert y_doc.writes.len() == 2
    let x_visible = document.conflicts(x_doc)
    let y_visible = document.conflicts(y_doc)
    assert x_visible.len() == 2
    assert y_visible.len() == 2
    assert xl in x_visible
    assert xr in x_visible
    assert yl not in x_visible
    assert yr not in x_visible
    assert yl in y_visible
    assert yr in y_visible
    assert xl not in y_visible
    assert xr not in y_visible
    assert document.winner(x_doc) == xr
    assert document.winner(y_doc) == yr
  }

  let replayed = change.import_change(forward, x_left)?
  assert change.register(replayed, "x") == change.register(forward, "x")
  assert change.register(replayed, "y") == change.register(forward, "y")
}

test reject_invalid_actor_sequences { |ctx|
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let body = body_of(first)?
  let empty = change.empty()
  let state = change.import_change(empty, first)?
  let seq3_chunk = replace_byte(body, 3, 3)? |> rechunk(_)?
  assert change.decode(seq3_chunk)?.seq == 3
  assert change.import_change(empty, seq3_chunk) is Err(_)
  let seq2_without_dependency = replace_byte(body, 3, 2)? |> rechunk(_)?
  assert change.decode(seq2_without_dependency)?.seq == 2
  assert change.import_change(state, seq2_without_dependency) is Err(_)
  let seq0_chunk = replace_byte(body, 3, 0)? |> rechunk(_)?
  assert change.import_change(empty, seq0_chunk) is Err(_)
}

test reject_non_scalar_text_change { |ctx|
  let text = (ctx.core_dir / p"fixtures/changes/text.bin").read_bytes()?
  assert change.decode(text) is Err(_)
  assert change.import_change(change.empty(), text) is Err(_)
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
  let extra_bytes = bytes.concat([body, bytes.from_ints([0])?])
  assert change.decode(rechunk(extra_bytes)?) is Err(_)
  let unsigned_overlong = replace_range(body, 0, 1, bytes.from_ints([128, 0])?)?
  assert change.decode(rechunk(unsigned_overlong)?) is Err(_)
  let signed_positive_overlong = replace_range(body, 5, 5, bytes.from_ints([128, 0])?)?
  assert change.decode(rechunk(signed_positive_overlong)?) is Err(_)
  let signed_negative_overlong = replace_range(body, 5, 5, bytes.from_ints([255, 127])?)?
  assert change.decode(rechunk(signed_negative_overlong)?) is Err(_)
}

test register_predecessors_require_causal_history { |ctx|
  let names = ["single_first", "single_second", "branch_left", "branch_right"]
  let branches = [(ctx.core_dir / f"fixtures/changes/{name}.bin").read_bytes()? for name in names]
  let resolved = (ctx.core_dir / p"fixtures/changes/resolved.bin").read_bytes()?
  let base = change.import_changes(change.empty(), branches)?
  assert change.import_change(base, resolved)?.heads == [change.decode(resolved)?.hash]
  # The same change without its second dependency, which wrote one of the values it replaces.
  let body = body_of(resolved)?
  let uncovered = rechunk(bytes.concat([bytes.from_ints([1])?, body[1..33], body[65..]]))?
  assert change.decode(uncovered)?.operation == change.decode(resolved)?.operation
  assert change.decode(uncovered)?.dependencies == [change.decode(branches[2])?.hash]
  assert change.import_change(base, uncovered) is Err(_)
  assert change.import_unordered(change.empty(), [@branches, uncovered]) is Err(_)
  assert change.import_unordered(change.empty(), [branches[0], branches[2], uncovered, branches[1], branches[3]]) is Err(_)
  assert change.import_unordered(change.empty(), [uncovered, @branches]) is Err(_)
}

# Automerge 3.6.0 takes most of these but cannot reload its document afterwards.
# reference/list_check.cjs records what it does with each kind.
test reject_other_spellings_of_columns { |ctx|
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()? |> body_of(_)?
  let header = first.find(b"\x06\x15\x034\x01") ?? -1
  let data = first.find(b"\x7f\x01x\x01\x7f\x01") ?? -1
  assert header > 0 and data == header + 13
  assert first[first.len() - 2..] == b"\x7f\0"
  let before = first[..header]
  let columns = first[data..]
  # The columns are key, insert flags, action, value metadata, value, predecessor count.
  let same = bytes.concat([before, b"\x06\x15\x034\x01B\x02V\x02W\x05p\x02", columns])
  assert same == first
  let rest = columns[..columns.len() - 2]
  let spellings: Map[List[Bytes]] = {
    "count as a run of one": [b"\x06\x15\x034\x01B\x02V\x02W\x05p\x02", rest, b"\x01\0"],
    "null run of none": [b"\x06\x15\x034\x01B\x02V\x02W\x05p\x04", rest, b"\x7f\0\0\0"],
    "key as a run of one": [b"\x06\x15\x034\x01B\x02V\x02W\x05p\x02", b"\x01", columns[1..]],
    "empty flag run": [b"\x06\x15\x034\x02B\x02V\x02W\x05p\x02", columns[..4], b"\0", columns[4..]],
    "empty predecessor counters": [b"\x07\x15\x034\x01B\x02V\x02W\x05p\x02s\0", columns],
    "empty predecessor columns": [b"\x08\x15\x034\x01B\x02V\x02W\x05p\x02q\0s\0", columns],
    "empty element column": [b"\x07\x11\0\x15\x034\x01B\x02V\x02W\x05p\x02", columns],
    "null element column": [b"\x07\x11\x02\x15\x034\x01B\x02V\x02W\x05p\x02\0\x01", columns],
    "mark expansion of false": [b"\x07\x15\x034\x01B\x02V\x02W\x05p\x02\x94\x01\x01", columns, b"\x01"],
  }
  for {key: name, value: parts} in spellings {
    assert change.decode(rechunk(bytes.concat([before, @parts]))?) is Err(_), name
  }
}

test reject_other_spellings_of_actors_and_predecessors { |ctx|
  let body = (ctx.core_dir / p"fixtures/changes/resolved.bin").read_bytes()? |> body_of(_)?
  let actors = body.find(b"\x02\x01\x01\x01\x02\x08") ?? -1
  let predecessors = body.find(b"~\x01\x02~\x02\0") ?? -1
  assert actors > 0 and predecessors == body.len() - 6
  let swapped = replace_range(body, predecessors, 3, b"~\x02\x01")?
  assert change.decode(rechunk(swapped)?) is Err(_)
  # Both the table and the references to it reversed: the same predecessors in the same order.
  assert change.decode(rechunk(replace_range(swapped, actors, 5, b"\x02\x01\x02\x01\x01")?)?) is Err(_)
  for table in [b"\x03\x01\x01\x01\x02\x01\x02", b"\x03\x01\x01\x01\x02\x01\x03", b"\x03\x01\x01\x01\x02\x01\t"] {
    assert change.decode(rechunk(replace_range(body, actors, 5, table)?)?) is Err(_)
  }
}

test import_list_creation_and_concurrent_inserts { |ctx|
  let create = (ctx.core_dir / p"fixtures/changes/list_create.bin").read_bytes()?
  let left = (ctx.core_dir / p"fixtures/changes/list_left.bin").read_bytes()?
  let right = (ctx.core_dir / p"fixtures/changes/list_right.bin").read_bytes()?
  let after = (ctx.core_dir / p"fixtures/changes/list_after.bin").read_bytes()?
  let create_decoded = change.decode(create)?
  let creation = created(create_decoded)?
  assert creation.key == "items"
  assert creation.object == document.Id(actor: 5, counter: 1)
  assert create_decoded.actor == 5
  assert create_decoded.seq == 1
  assert create_decoded.dependencies == []
  let left_decoded = change.decode(left)?
  assert inserted(left_decoded)?.object == document.Id(actor: 5, counter: 1)
  assert inserted(left_decoded)?.inserts.len() == 2
  assert inserted(left_decoded)?.inserts[0] == document.ListInsert(actor: 5, counter: 2, after: null, value: "a1")
  assert inserted(left_decoded)?.inserts[1] == document.ListInsert(actor: 5, counter: 3, after: null, value: "a2")
  assert left_decoded.dependencies == [create_decoded.hash]
  let right_decoded = change.decode(right)?
  assert inserted(right_decoded)?.object == document.Id(actor: 5, counter: 1)
  assert inserted(right_decoded)?.inserts.len() == 1
  assert inserted(right_decoded)?.inserts[0] == document.ListInsert(actor: 6, counter: 2, after: null, value: "b1")
  assert right_decoded.dependencies == [create_decoded.hash]
  let after_decoded = change.decode(after)?
  assert inserted(after_decoded)?.object == document.Id(actor: 5, counter: 1)
  assert inserted(after_decoded)?.inserts.len() == 1
  assert inserted(after_decoded)?.inserts[0] == document.ListInsert(
    actor: 7,
    counter: 4,
    after: document.Id(actor: 5, counter: 3),
    value: "tail",
  )
  assert left_decoded.hash in after_decoded.dependencies
  assert right_decoded.hash in after_decoded.dependencies
  let empty = change.empty()
  let base = change.import_change(empty, create)?
  assert change.list_values(base, "items") == []
  assert change.import_change(empty, left) is Err(_)
  let forward = change.import_changes(base, [left, right])?
  let backward = change.import_changes(base, [right, left])?
  assert change.list_values(forward, "items") == ["a2", "b1", "a1"]
  assert change.list_values(backward, "items") == ["a2", "b1", "a1"]
  assert document.list_order(change.list(forward, "items")) == document.list_order(change.list(backward, "items"))
  assert change.register(forward, "items").writes == []
  let replayed = change.import_change(forward, left)?
  assert replayed == forward
  assert change.import_changes(base, [left, right, left])? == forward
  let final_forward = change.import_change(forward, after)?
  let final_backward = change.import_change(backward, after)?
  assert change.list_values(final_forward, "items") == ["a2", "tail", "b1", "a1"]
  assert change.list_values(final_backward, "items") == ["a2", "tail", "b1", "a1"]
  assert document.list_order(change.list(final_forward, "items")) == document.list_order(
    change.list(final_backward, "items"),
  )
  assert change.import_change(base, after) is Err(_)
  assert change.import_change(final_forward, after)? == final_forward
  assert change.import_changes(base, [left, right, left, after, right, after])? == final_forward
}

test list_references_require_causal_history { |ctx|
  let create = (ctx.core_dir / p"fixtures/changes/list_create.bin").read_bytes()?
  let left = (ctx.core_dir / p"fixtures/changes/list_left.bin").read_bytes()?
  let right = (ctx.core_dir / p"fixtures/changes/list_right.bin").read_bytes()?
  let after = (ctx.core_dir / p"fixtures/changes/list_after.bin").read_bytes()?
  let base = change.import_changes(change.empty(), [create, left, right])?
  let body = body_of(after)?
  let unrelated = rechunk(bytes.concat([bytes.from_ints([1])?, body[1..33], body[65..]]))?
  assert change.decode(unrelated)?.dependencies == [change.decode(right)?.hash]
  assert change.import_change(base, unrelated) is Err(_)
}

test list_and_scalar_key_conflicts_are_rejected_in_both_orders { |ctx|
  let create = (ctx.core_dir / p"fixtures/changes/list_create.bin").read_bytes()?
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let body = body_of(create)? |> replace_byte(_, 14, 3)?
  assert body[25..30] == bytes.from_text("items")
  let list_x = replace_range(body, 24, 6, b"\x01x")? |> rechunk(_)?
  assert created(change.decode(list_x)?)?.key == "x"
  assert change.import_changes(change.empty(), [list_x, first]) is Err(_)
  assert change.import_changes(change.empty(), [first, list_x]) is Err(_)
}

test list_keys_integrate_with_map_registers { |ctx|
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let second = (ctx.core_dir / p"fixtures/changes/single_second.bin").read_bytes()?
  let create = (ctx.core_dir / p"fixtures/changes/list_create.bin").read_bytes()?
  let left = (ctx.core_dir / p"fixtures/changes/list_left.bin").read_bytes()?
  let right = (ctx.core_dir / p"fixtures/changes/list_right.bin").read_bytes()?
  let empty = change.empty()
  let state = change.import_changes(empty, [create, first, left, second, right])?
  assert state.registers.len() == 1
  assert state.lists.len() == 1
  assert state.list_objects.len() == 1
  let x_doc = change.register(state, "x")
  assert x_doc.writes.len() == 2
  assert document.conflicts(x_doc).len() == 2
  assert document.winner(x_doc) == scalar(change.decode(second)?)?.writes[0]
  assert change.list_values(state, "items") == ["a2", "b1", "a1"]
  assert change.register(state, "items").writes == []
  assert change.list(state, "x").inserts == []
  let replayed = change.import_changes(state, [left, second, first])?
  assert replayed == state
}

test reject_unsupported_list_formats { |ctx|
  let create = (ctx.core_dir / p"fixtures/changes/list_create.bin").read_bytes()?
  let left = (ctx.core_dir / p"fixtures/changes/list_left.bin").read_bytes()?
  let right = (ctx.core_dir / p"fixtures/changes/list_right.bin").read_bytes()?
  let after = (ctx.core_dir / p"fixtures/changes/list_after.bin").read_bytes()?
  let create_body = body_of(create)?
  let create_action = create_body.find(bytes.from_ints([127, 2, 127, 0, 127, 0])?)
  assert create_action != null
  let create_action_offset = create_action + 1
  let map_body = replace_byte(create_body, create_action_offset, 0)?
  assert change.decode(rechunk(map_body)?) is Err(_)
  let text_body = replace_byte(create_body, create_action_offset, 4)?
  assert change.decode(rechunk(text_body)?) is Err(_)
  let right_body = body_of(right)?
  let insert_action = right_body.find(bytes.from_ints([127, 1, 127, 38])?)
  assert insert_action != null
  let insert_action_offset = insert_action + 1
  let delete_body = replace_byte(right_body, insert_action_offset, 3)?
  assert change.decode(rechunk(delete_body)?) is Err(_)
  let invalid_utf8_at = right_body.find(bytes.from_text("b1"))
  assert invalid_utf8_at != null
  let value_offset = invalid_utf8_at
  assert change.decode(rechunk(replace_byte(right_body, value_offset, 255)?)?) is Err(_)
  assert change.decode(rechunk(replace_byte(right_body, value_offset - 1, 21)?)?) is Err(_)
  assert change.decode(rechunk(replace_byte(right_body, value_offset + 3, 1)?)?) is Err(_)
  let empty = change.empty()
  let base = change.import_change(empty, create)?
  let obj_at = right_body.find(bytes.from_ints([127, 1, 127, 0])?)
  assert obj_at != null
  let obj_offset = obj_at + 1
  let unknown_object = replace_byte(right_body, obj_offset, 2)? |> rechunk(_)?
  assert inserted(change.decode(unknown_object)?)?.object == document.Id(actor: 5, counter: 2)
  assert change.import_change(base, unknown_object) is Err(_)
  let siblings = change.import_changes(base, [left, right])?
  let after_body = body_of(after)?
  let key_at = after_body.find(bytes.from_ints([127, 3, 0, 1])?)
  assert key_at != null
  let key_offset = key_at + 1
  let missing_parent = replace_byte(after_body, key_offset, 1)? |> rechunk(_)?
  assert inserted(change.decode(missing_parent)?)?.inserts[0].after == document.Id(actor: 5, counter: 1)
  assert change.import_change(siblings, missing_parent) is Err(_)
}

test encode_matches_reference_fixtures { |ctx|
  let timestamp = 1760000000
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let second = (ctx.core_dir / p"fixtures/changes/single_second.bin").read_bytes()?
  let blank = (ctx.core_dir / p"fixtures/changes/blank.bin").read_bytes()?
  let branch_left = (ctx.core_dir / p"fixtures/changes/branch_left.bin").read_bytes()?
  let branch_right = (ctx.core_dir / p"fixtures/changes/branch_right.bin").read_bytes()?
  let multi = (ctx.core_dir / p"fixtures/changes/multi.bin").read_bytes()?
  let x_left = (ctx.core_dir / p"fixtures/changes/concurrent_x_left.bin").read_bytes()?
  let y_left = (ctx.core_dir / p"fixtures/changes/concurrent_y_left.bin").read_bytes()?
  assert change.encode_first(1, "x", "first", timestamp)? == first
  assert change.encode_first(2, "x", "second", timestamp)? == second
  assert change.encode_first(1, "x", "", timestamp)? == blank
  assert change.encode_first(1, "x", "x-left", timestamp)? == x_left
  assert change.encode_first(3, "y", "y-left", timestamp)? == y_left
  assert change.encode_overwrite(first, 1, "left", timestamp)? == branch_left
  assert change.encode_overwrite(second, 2, "right", timestamp)? == branch_right
  let first_decoded = change.decode(first)?
  let multi_spec = change.ChangeSpec(
    actor: 1,
    seq: 2,
    timestamp:,
    dependencies: [first_decoded.hash],
    edits: change.ScalarEdits(
      "x",
      [
        document.Write(actor: 1, counter: 2, value: "b", predecessors: [document.Id(actor: 1, counter: 1)]),
        document.Write(actor: 1, counter: 3, value: "c", predecessors: [document.Id(actor: 1, counter: 2)]),
      ],
    ),
  )
  assert change.encode(multi_spec)? == multi
}

test encode_roundtrip_and_overwrite_chain {
  let timestamp = 42
  let first = change.encode_first(7, "label", "one", timestamp)?
  let second = change.encode_overwrite(first, 7, "two", timestamp)?
  let third = change.encode_overwrite(second, 7, "three", timestamp)?
  let state = change.import_changes(change.empty(), [first, second, third])?
  let doc = change.register(state, "label")
  assert document.conflicts(doc).len() == 1
  assert document.winner(doc)?.value == "three"
  assert change.decode(second)?.dependencies == [change.decode(first)?.hash]
  assert change.decode(third)?.dependencies == [change.decode(second)?.hash]
  assert change.encode_first(7, "label", "one", timestamp)? == first
  let utf8 = change.encode_first(9, "clé", "café", timestamp)?
  let utf8_decoded = change.decode(utf8)?
  assert scalar(utf8_decoded)?.key == "clé"
  assert scalar(utf8_decoded)?.writes[0].value == "café"
  let utf8_state = change.import_change(change.empty(), utf8)?
  assert document.winner(change.register(utf8_state, "clé"))?.value == "café"
  let multi_first = change.encode_first(4, "k", "a", timestamp)?
  let multi_spec = change.ChangeSpec(
    actor: 4,
    seq: 2,
    timestamp:,
    dependencies: [change.decode(multi_first)?.hash],
    edits: change.ScalarEdits(
      "k",
      [
        document.Write(actor: 4, counter: 2, value: "bb", predecessors: [document.Id(actor: 4, counter: 1)]),
        document.Write(actor: 4, counter: 3, value: "ccc", predecessors: [document.Id(actor: 4, counter: 2)]),
      ],
    ),
  )
  let multi = change.encode(multi_spec)?
  let multi_decoded = change.decode(multi)?
  assert scalar(multi_decoded)?.writes[0].value == "bb"
  assert scalar(multi_decoded)?.writes[1].value == "ccc"
  let multi_state = change.import_changes(change.empty(), [multi_first, multi])?
  assert document.winner(change.register(multi_state, "k"))?.value == "ccc"
}

test reject_invalid_encode_inputs { |ctx|
  let timestamp = 0
  let write = document.Write(actor: 1, counter: 1, value: "v", predecessors: [])
  let valid = change.ChangeSpec(
    actor: 1,
    seq: 1,
    timestamp:,
    dependencies: [],
    edits: change.ScalarEdits("x", [write]),
  )
  let parent = change.decode(change.encode(valid)?)?
  assert change.encode(change.ChangeSpec(actor: 1, seq: 2, timestamp:, dependencies: [], edits: valid.edits)) is Err(_)
  assert change.encode_first(-1, "x", "v", timestamp) is Err(_)
  assert change.encode_first(256, "x", "v", timestamp) is Err(_)
  assert change.encode(change.ChangeSpec(actor: 1, seq: 0, timestamp:, dependencies: [], edits: valid.edits)) is Err(_)
  assert change.encode(
    change.ChangeSpec(actor: 1, seq: 1, timestamp:, dependencies: [], edits: change.ScalarEdits("x", [])),
  ) is Err(_)
  let multi_actor = document.Write(actor: 2, counter: 2, value: "v", predecessors: [document.Id(actor: 1, counter: 1)])
  assert change.encode(
    change.ChangeSpec(
      actor: 1,
      seq: 1,
      timestamp:,
      dependencies: [],
      edits: change.ScalarEdits("x", [write, multi_actor]),
    ),
  ) is Err(_)
  let gap = document.Write(actor: 1, counter: 3, value: "v", predecessors: [document.Id(actor: 1, counter: 1)])
  assert change.encode(
    change.ChangeSpec(actor: 1, seq: 1, timestamp:, dependencies: [], edits: change.ScalarEdits("x", [write, gap])),
  ) is Err(_)
  let zero = document.Write(actor: 1, counter: 0, value: "v", predecessors: [])
  assert change.encode(
    change.ChangeSpec(actor: 1, seq: 1, timestamp:, dependencies: [], edits: change.ScalarEdits("x", [zero])),
  ) is Err(_)
  let self_pred = document.Write(actor: 1, counter: 2, value: "v", predecessors: [document.Id(actor: 1, counter: 2)])
  assert change.encode(
    change.ChangeSpec(
      actor: 1,
      seq: 2,
      timestamp:,
      dependencies: [parent.hash],
      edits: change.ScalarEdits("x", [write, self_pred]),
    ),
  ) is Err(_)
  let foreign_pred = document.Write(
    actor: 1,
    counter: 2,
    value: "v",
    predecessors: [document.Id(actor: 2, counter: 1)],
  )
  assert change.encode(
    change.ChangeSpec(
      actor: 1,
      seq: 2,
      timestamp:,
      dependencies: [parent.hash],
      edits: change.ScalarEdits("x", [write, foreign_pred]),
    ),
  ) is Err(_)
  let repeated = document.Write(
    actor: 1,
    counter: 3,
    value: "v",
    predecessors: [document.Id(actor: 1, counter: 1), document.Id(actor: 1, counter: 1)],
  )
  assert change.encode(
    change.ChangeSpec(
      actor: 1,
      seq: 2,
      timestamp:,
      dependencies: [parent.hash],
      edits: change.ScalarEdits("x", [write, repeated]),
    ),
  ) is Err(_)
  let descending = document.Write(
    actor: 1,
    counter: 4,
    value: "v",
    predecessors: [document.Id(actor: 1, counter: 3), document.Id(actor: 1, counter: 1)],
  )
  let three = document.Write(actor: 1, counter: 2, value: "v", predecessors: [document.Id(actor: 1, counter: 1)])
  let another = document.Write(actor: 1, counter: 3, value: "v", predecessors: [document.Id(actor: 1, counter: 2)])
  assert change.encode(
    change.ChangeSpec(
      actor: 1,
      seq: 2,
      timestamp:,
      dependencies: [parent.hash],
      edits: change.ScalarEdits("x", [three, another, descending]),
    ),
  ) is Err(_)
  assert change.encode(
    change.ChangeSpec(actor: 1, seq: 1, timestamp:, dependencies: ["00"], edits: valid.edits),
  ) is Err(_)
  let bad_dependency = "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"
  assert change.encode(
    change.ChangeSpec(actor: 1, seq: 1, timestamp:, dependencies: [bad_dependency], edits: valid.edits),
  ) is Err(_)
  let dependencies: List[Str] = collect {
    var di = 0
    while di < 1025 {
      yield "0000000000000000000000000000000000000000000000000000000000000000"
      di = di + 1
    }
  }
  assert change.encode(
    change.ChangeSpec(actor: 1, seq: 1, timestamp:, dependencies:, edits: valid.edits),
  ) is Err(_)
  let writes: List[document.Write] = collect {
    var wi = 0
    while wi < 257 {
      yield document.Write(actor: 1, counter: wi + 1, value: "v", predecessors: [])
      wi = wi + 1
    }
  }
  assert change.encode(
    change.ChangeSpec(
      actor: 1,
      seq: 1,
      timestamp:,
      dependencies: [],
      edits: change.ScalarEdits(key: "x", writes:),
    ),
  ) is Err(_)
  let huge = collect {
    var hi = 0
    while hi < 4097 {
      yield "x"
      hi = hi + 1
    }
  }
  var oversized = ""
  for part in huge {
    oversized = oversized + part
  }

  assert change.encode_first(1, "x", oversized, timestamp) is Err(_)
  assert change.encode_first(1, oversized, "v", timestamp) is Err(_)
  var exact = ""
  while exact.byte_len() < 4096 {
    exact = exact + "x"
  }

  let exact_bytes = change.encode_first(1, exact, exact, timestamp)?
  let exact_decoded = change.decode(exact_bytes)?
  assert scalar(exact_decoded)?.key == exact
  assert scalar(exact_decoded)?.writes[0].value == exact
  let first = (ctx.core_dir / p"fixtures/changes/single_first.bin").read_bytes()?
  let create = (ctx.core_dir / p"fixtures/changes/list_create.bin").read_bytes()?
  let multi = (ctx.core_dir / p"fixtures/changes/multi.bin").read_bytes()?
  assert change.encode_overwrite(first, 2, "left", timestamp) is Err(_)
  assert change.encode_overwrite(multi, 1, "left", timestamp) is Err(_)
  assert change.encode_overwrite(create, 5, "left", timestamp) is Err(_)
  assert change.encode_overwrite(bytes.from_text("bad"), 1, "left", timestamp) is Err(_)
}
