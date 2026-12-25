##! Whole documents. Expected bytes are the fixtures that
##! reference/generate.cjs wrote with Automerge 3.6.0, and the documents
##! shown were compared with it by reference/replica_check.cjs.
use replica
use wire

const ONE = "11111111111111111111111111111111"
const TWO = "22222222222222222222222222222222"
const THREE = "33333333333333333333333333333333"
const NAMES = ["plan_start", "plan_ana", "plan_ben", "plan_settled"]

pure key(name: Str) -> List[replica.Step] {
  [.Key(name)]
}

pure item(name: Str, index: Int) -> List[replica.Step] {
  [.Key(name), .At(index)]
}

pure text(value: Str) -> replica.Action {
  .Set(.Text(value))
}

proc fixture(root: Path, name: Str) -> Result[Bytes] {
  (root / "fixtures/changes" / f"{name}.bin").read_bytes()?
}

# Set the checksum of a change whose bytes were edited.
pure resign(chunk: Bytes) -> Result[Bytes, Error] {
  let digest = chunk[8..].sha256().hex()
  Ok(bytes.concat([chunk[..4], wire.hex_bytes(digest.byte_slice(0, 8), 4)?, chunk[8..]]))
}

pure plan() -> List[replica.Edit] {
  [
    .Put(key("map"), .Make(.MapObject)),
    .Put([.Key("map"), .Key("inner")], .Make(.ListObject)),
    .Insert([.Key("map"), .Key("inner"), .At(0)], [.Make(.ListObject), .Set(.Whole(2))]),
    .Insert([.Key("map"), .Key("inner"), .At(0), .At(0)], [.Set(.Truth(true)), .Make(.MapObject)]),
    .Put([.Key("map"), .Key("inner"), .At(0), .At(1), .Key("deep")], text("v")),
    .Put(key("count"), .Set(.Counter(5))),
    .Put(key("list"), .Make(.ListObject)),
    .Insert(item("list", 0), [text("a"), text("b"), text("c")]),
  ]
}

test every_reference_change_is_written_again_unchanged { |ctx|
  let names = [
    "single_first",
    "resolved",
    "multi",
    "blank",
    "text",
    "list_create",
    "list_after",
    "list_delete",
    "list_mixed",
    "everything",
    @NAMES,
  ]
  for name in names {
    let chunk = fixture(ctx.core_dir, name)?
    assert replica.encode(replica.decode(chunk)?)? == chunk, name
  }
}

test every_kind_of_value_and_object_is_read { |ctx|
  let chunk = fixture(ctx.core_dir, "everything")?
  assert replica.decode(chunk)?.message == "every kind"
  let state = replica.deliver(replica.empty(), [chunk])?.state
  let scalars = replica.conflicts(state, key("scalars"))?
  assert scalars |> all .action == replica.Make(replica.ListObject)
  let values: List[replica.Value] = [
    .Nothing,
    .Truth(true),
    .Truth(false),
    .Whole(-5),
    .Unsigned(300),
    .Real(1.5),
    .Real("inf" as Float),
    .Text("é"),
    .Blob(b"\0\xff"),
    .Time(-1500),
    .Counter(7),
  ]
  for i in range(values.len()) {
    let shown = replica.conflicts(state, item("scalars", i))?
    assert shown.len() == 1 and shown[0].action == .Set(values[i]), f"value {i}"
  }

  let shown = replica.show(state)
  assert json.encode(shown["nested"])? == "{\"empty\":{},\"list\":[[1,[2]],{\"deep\":{\"deeper\":\"v\"}}]}"
  assert json.encode(shown["text"])? == "\"hé😀\""
}

test offline_branches_converge { |ctx|
  let chunks = [fixture(ctx.core_dir, name)? for name in NAMES]
  let all = replica.deliver(replica.empty(), chunks)?
  assert all.pending.is_empty()
  assert json.encode(replica.show(all.state))? == "{\"budget\":90,\"tasks\":[{\"done\":true,\"name\":\"Book the train early\"},{\"name\":\"Pack\"}],\"title\":\"Rome, then Oslo\"}"
  for order in [[3, 2, 1, 0], [2, 0, 3, 1], [1, 1, 3, 0, 2, 0]] {
    let {state, pending} = replica.deliver(replica.empty(), [chunks[i] for i in order])?
    assert pending.is_empty()
    assert replica.objects(state) == replica.objects(all.state)
    assert replica.heads(state) == replica.heads(all.state)
    assert replica.validate(state)? == state
  }

  let early = replica.deliver(replica.empty(), [chunks[3], chunks[1], chunks[0], chunks[3]])?
  assert early.pending == [chunks[3]]
  let done = replica.deliver(early.state, [chunks[2], @early.pending])?
  assert replica.objects(done.state) == replica.objects(all.state)
  # What one replica lacks is what the other one sends.
  assert replica.changes_since(all.state, replica.heads(early.state)).len() == 2
  assert replica.changes_since(all.state, replica.heads(all.state)) == []
}

test lists_in_lists_keep_their_own_order {
  let made = replica.edit(replica.empty(), ONE, plan(), 0)?
  let more = replica.edit(
    made.state,
    ONE,
    [
      .Insert([.Key("map"), .Key("inner"), .At(0), .At(0)], [.Set(.Whole(0))]),
      .Insert([.Key("map"), .Key("inner"), .At(1)], [.Set(.Whole(1))]),
      .Insert([.Key("map"), .Key("inner"), .At(0), .At(3)], [.Set(.Nothing)]),
    ],
    0,
  )?
  let shown = replica.show(more.state)
  assert json.encode(shown["map"])? == "{\"inner\":[[0,true,{\"deep\":\"v\"},null],1,2]}"
  assert replica.validate(more.state)? == more.state
  let other = replica.deliver(replica.empty(), [more.change, made.change])?.state
  assert replica.objects(other) == replica.objects(more.state)
}

test long_lists_split_into_blocks {
  let start = replica.edit(replica.empty(), ONE, [.Put(key("list"), .Make(.ListObject))], 0)?.state
  let edits: List[replica.Edit] = [.Insert(item("list", i * 7 % (i + 1)), [.Set(.Whole(i))]) for i in range(400)]
  let {state, change} = replica.edit(start, ONE, edits, 0)?
  let one_by_one = replica.edit(state, ONE, [.Put(item("list", 399), .Delete), .Put(item("list", 0), .Delete)], 0)?.state
  var plain = []
  for i in range(400) {
    let at = i * 7 % (i + 1)
    plain = [@plain[..at], i, @plain[at..]]
  }

  assert json.encode(replica.show(state))? == json.encode({list: plain})?
  assert json.encode(replica.show(one_by_one))? == json.encode({list: plain[1..399]})?
  assert replica.validate(one_by_one)? == one_by_one
  assert replica.objects(replica.deliver(start, [change])?.state) == replica.objects(state)
}

test counters_add_up_and_lose_to_what_replaces_them {
  let base = replica.edit(replica.empty(), ONE, plan(), 0)?.state
  let left = replica.edit(base, ONE, [.Put(key("count"), .Increment(2)), .Put(key("count"), .Increment(-9))], 0)?
  let right = replica.edit(base, TWO, [.Put(key("count"), .Increment(10))], 0)?
  let reset = replica.edit(base, THREE, [.Put(key("count"), text("gone"))], 0)?
  let both = replica.deliver(base, [left.change, right.change])?.state
  assert replica.conflicts(both, key("count"))? == [replica.Entry(f"8@{ONE}", .Set(.Counter(8)))]
  for order in [[left, right, reset], [reset, left, right]] {
    let state = replica.deliver(base, [local.change for local in order])?.state
    assert replica.conflicts(state, key("count"))? |> all .action == text("gone")
  }

  # An increment also replaces what it finds next to the counter, as in Automerge.
  let again = replica.edit(base, TWO, [.Put(key("count"), .Set(.Counter(50)))], 0)?
  let mixed = replica.deliver(base, [again.change, reset.change])?.state
  assert replica.conflicts(mixed, key("count"))?.len() == 2
  let raised = replica.edit(mixed, ONE, [.Put(key("count"), .Increment(1))], 0)?.state
  let left_over = replica.conflicts(raised, key("count"))?
  assert left_over.len() == 1 and left_over[0].action == .Set(.Counter(51))
  assert replica.edit(raised, ONE, [.Put(key("count"), .Set(.Counter(51)))], 0) is Err(_)
}

# Automerge 3.6.0 made the bytes in the next two tests with the same edits.
test writing_the_shown_value_deletes_what_conflicts_with_it {
  let base = replica.edit(replica.empty(), "01", [.Put(key("k"), text("z"))], 0)?.state
  let left = replica.edit(base, "02", [.Put(key("k"), text("x"))], 0)?
  let right = replica.edit(base, "03", [.Put(key("k"), text("y"))], 0)?
  let both = replica.deliver(base, [left.change, right.change])?.state
  let {state, change} = replica.edit(both, "04", [.Put(key("k"), text("y"))], 0)?
  assert change.hex() == "856f4a835bb36bf801670217b3ce97cf58aef8bede1418b79900255e0d793aa7e16abdb94920daa7980e5551fdf7af79785337c080cace69c3f6ff622ba267677284d9ec29014d4c15b9530104010300000101020715033401420256027002710273027f016b017f037f007f017f017f02"
  assert replica.conflicts(state, key("k"))? == [replica.Entry("2@03", text("y"))]
  assert replica.validate(state)? == state
  # The value the loser holds is written, and an increment made elsewhere at the
  # same time survives.
  let loser = replica.decode(replica.edit(both, "04", [.Put(key("k"), text("x"))], 0)?.change)?
  assert loser.operations[0].action == text("x") and loser.operations[0].predecessors.len() == 2
  let one = replica.edit(base, "02", [.Put(key("k"), .Set(.Counter(1)))], 0)?
  let two = replica.edit(base, "03", [.Put(key("k"), .Set(.Counter(2)))], 0)?
  let counters = replica.deliver(base, [one.change, two.change])?.state
  let settled = replica.edit(counters, "04", [.Put(key("k"), .Set(.Counter(2)))], 0)?
  let raised = replica.edit(counters, "05", [.Put(key("k"), .Increment(10))], 0)?
  let after = replica.deliver(settled.state, [raised.change])?.state
  assert replica.conflicts(after, key("k"))? == [replica.Entry("2@03", .Set(.Counter(12)))]
}

test changes_without_operations_are_kept {
  let hexes = [
    "856f4a83f679b1c501200001010101000000061503340142025602570170027f016b017f017f167a7f00",
    "856f4a833a3f3b77012901f679b1c5586a786b5faf62c669bef0056b8ae05b176128dd7cc8f82738c1296a0101020200000000",
    "856f4a8342cc77190129013a3f3b7708071ad3ed0de55db70b7c4af027e987f65ff0a27f98cdd2a43ad4e20101030200000000",
    "856f4a833df11a1d01400142cc77195263ccdbcb11eaeb6fdbab8a9627bd33af5df9f6bb04e3d8513a7b8b01010402000000061503340142025602570170027f0161017f017f16767f00",
  ]
  let chunks = [wire.hex_bytes(hex, hex.byte_len() / 2)? for hex in hexes]
  for chunk in chunks {
    assert replica.encode(replica.decode(chunk)?)? == chunk
  }

  for order in [[0, 1, 2, 3], [3, 2, 1, 0], [2, 0, 3, 1]] {
    let {state, pending} = replica.deliver(replica.empty(), [chunks[i] for i in order])?
    assert pending.is_empty() and replica.validate(state)? == state
    assert json.encode(replica.show(state))? == "{\"a\":\"v\",\"k\":\"z\"}"
    assert replica.changes_since(state, []).len() == 4
  }

  # The author's next edit takes the same counter, and names the empty changes.
  let state = replica.deliver(replica.empty(), chunks[..3])?.state
  assert replica.edit(state, "01", [.Put(key("a"), text("v"))], 0)?.change == chunks[3]
  let last = replica.decode(chunks[3])?
  let skipping = replica.encode({...last, dependencies: [replica.decode(chunks[1])?.hash]})?
  assert replica.deliver(state, [skipping]) is Err(_)
  # An author can also start with one.
  let first = replica.encode({...last, seq: 1, start_op: 1, dependencies: [], operations: []})?
  let started = replica.deliver(replica.empty(), [first])?.state
  assert replica.validate(started)? == started and replica.show(started).is_empty()
}

test counters_past_64_bits_add_up_the_same_in_every_order {
  let highest = 9223372036854775807
  let base = replica.edit(replica.empty(), "01", [.Put(key("c"), .Set(.Counter(0)))], 0)?.state
  let up = replica.edit(base, "0a", [.Put(key("c"), .Increment(highest))], 0)?.change
  let one = replica.edit(base, "0b", [.Put(key("c"), .Increment(1))], 0)?.change
  let down = replica.edit(base, "0c", [.Put(key("c"), .Increment(-1))], 0)?.change
  for order in [[up, one, down], [up, down, one], [one, down, up], [down, one, up]] {
    let together = replica.deliver(base, order)?.state
    var state = base
    for chunk in order {
      state = replica.deliver(state, [chunk])?.state
      assert replica.validate(state)? == state
    }

    for held in [state, together, replica.deliver(replica.empty(), replica.changes_since(state, []))?.state] {
      assert replica.conflicts(held, key("c"))?[0].action == .Set(.Counter(highest))
    }
  }

  let past = replica.deliver(base, [up, one])?.state
  assert replica.conflicts(past, key("c"))?[0].action == .Set(.Counter(-highest - 1))
  assert replica.edit(past, "0d", [.Put(key("c"), .Increment(-1))], 0) is Err(_)
}

test messages_may_be_long {
  let message = "m".repeat(1048577)?
  let {change, ..} = replica.edit(replica.empty(), ONE, [.Put(key("x"), text("v"))], 0, message:)?
  assert replica.decode(change)?.message == message
}

test edits_check_their_arguments {
  let base = replica.edit(replica.empty(), ONE, plan(), 0)?.state
  let nan = "nan" as Float
  let refused: List[List[replica.Edit]] = [
    [],
    [.Put([], text("v"))],
    [.Insert([], [text("v")])],
    [.Insert(key("list"), [text("v")])],
    [.Insert(item("list", 0), [])],
    [.Insert(item("list", 4), [text("v")])],
    [.Insert(item("list", -1), [text("v")])],
    [.Insert(item("list", 0), [.Delete])],
    [.Insert(item("list", 0), [.Increment(1)])],
    [.Put(item("list", 3), text("v"))],
    [.Put(item("list", -1), text("v"))],
    [.Put(item("list", 0), .Increment(1))],
    [.Put(item("count", 0), text("v"))],
    [.Put(item("map", 0), text("v"))],
    [.Put([.Key("list"), .Key("x")], text("v"))],
    [.Put([.Key("absent"), .Key("x")], text("v"))],
    [.Put([.Key("list"), .At(0), .Key("x")], text("v"))],
    [.Put(key("absent"), .Delete)],
    [.Put(key("absent"), .Increment(1))],
    [.Put(key("count"), .Set(.Counter(5)))],
    [.Put(key("count"), .Increment(9223372036854775807))],
    [.Put(key("x"), .Set(.Unsigned(-1)))],
    [.Put(key("x"), .Set(.Real(nan)))],
    [.Put(key("k".repeat(4097)?), text("v"))],
    [.Insert(item("list", 0), [text("v") for _ in range(65537)])],
  ]
  for i in range(refused.len()) {
    assert replica.edit(base, ONE, refused[i], 0) is Err(_), f"edit {i}"
  }

  for actor in ["", "1", "xy", "AA", "00".repeat(129)?] {
    assert replica.edit(base, actor, [.Put(key("x"), text("v"))], 0) is Err(_), actor
  }
}

test changes_built_wrongly_are_reported {
  let base = replica.edit(replica.empty(), ONE, plan(), 0)?
  let made = replica.edit(base.state, TWO, [.Put(item("list", 1), text("x")), .Put(key("map"), .Delete)], 7)?
  let good = replica.decode(made.change)?
  assert replica.encode(good)? == made.change
  let first = good.operations[0]
  let second = good.operations[1]
  let broken: List[replica.Change] = [
    {...good, actors: []},
    {...good, actors: [TWO]},
    {...good, actors: [TWO, ONE, THREE]},
    {...good, actors: [TWO, THREE, ONE]},
    {...good, seq: 0},
    {...good, start_op: 0},
    {...good, start_op: 5},
    {...good, start_op: wire.MAX_COUNTER},
    {...good, dependencies: ["ab"]},
    {...good, operations: []},
    {...good, operations: [{...first, object: 0}]},
    {...good, operations: [{...first, element: 0}]},
    {...good, operations: [{...first, element: first.object}]},
    {...good, operations: [{...first, insert: true}]},
    {...good, operations: [{...first, predecessors: []}]},
    {...good, operations: [{...first, predecessors: [@first.predecessors, @first.predecessors]}]},
    {...good, operations: [{...first, key: "k"}]},
    {...good, operations: [{...second, predecessors: []}]},
    {...good, operations: [{...second, element: first.element}]},
    {...good, operations: [{...second, object: -1}]},
  ]
  for i in range(broken.len()) {
    assert replica.encode(broken[i]) is Err(_), f"change {i}"
  }

  # Well formed, but at odds with the history.
  let absent = "00".repeat(32)?
  let refused: List[replica.Change] = [
    {...good, actors: [ONE, TWO]},
    {...good, dependencies: []},
    {...good, seq: 2},
    {...good, dependencies: [@good.dependencies, @good.dependencies]},
    {...good, operations: [{...first, element: first.element + 65536}]},
    {...good, operations: [{...first, predecessors: [first.predecessors[0] + 65536]}]},
    {...good, operations: [{...second, key: "list"}]},
    {...good, operations: [{...second, object: first.object}]},
  ]
  for i in range(refused.len()) {
    let bytes = replica.encode(refused[i])
    assert bytes is Err(_) or replica.deliver(base.state, [bytes?]) is Err(_), f"change {i}"
  }

  let waiting = replica.encode({...good, dependencies: [absent]})?
  assert replica.deliver(base.state, [waiting])?.pending == [waiting]
}

test unsupported_formats_are_named { |ctx|
  let chunk = fixture(ctx.core_dir, "plan_start")?
  let compressed = resign(bytes.concat([chunk[..8], b"\x02", chunk[9..]]))?
  let trailing = bytes.concat([chunk, b"\0"])
  let damaged = bytes.concat([chunk[..chunk.len() - 1], b"\x02"])
  for {key: reason, value: bad} in {
    ["compressed changes unsupported"]: compressed,
    ["change length mismatch"]: trailing,
    ["invalid change checksum"]: damaged,
  } {
    if let Err(problem) = replica.decode(bad) {
      assert reason in problem.message, problem.message
    } else {
      fail reason
    }
  }
}

test states_built_wrongly_are_reported {
  let base = replica.edit(replica.empty(), ONE, plan(), 0)?
  let next = replica.edit(base.state, TWO, [.Put(item("list", 1), text("x")), .Put(key("count"), .Increment(1))], 0)?
  let good = next.state
  assert replica.validate(good)? == good
  # The same operations in a change that names no dependency, so that nothing
  # covers the list, the element and the counter it refers to.
  let loose = replica.encode({...replica.decode(next.change)?, dependencies: []})?
  let hash = replica.heads(good)[0]
  let shelf = hash.byte_slice(0, 2)
  let record = good.changes[shelf][hash]
  let loose_hash = replica.decode(loose)?.hash
  let uncovered: replica.State = {
    ...good,
    heads: [
      loose_hash,
      @replica.heads(base.state),
    ] |> sort,
    changes: base.state.changes.set(
      loose_hash.byte_slice(0, 2),
      {
        [loose_hash]: replica.Applied(chunk: loose, dependencies: [], last_op: record.last_op, reach: [0, record.last_op]),
      },
    ),
  }
  let broken: List[replica.State] = [
    uncovered,
    {...good, heads: []},
    {...good, highest: good.highest + 1},
    {...good, changes: base.state.changes},
    {...good, changes: good.changes.set(shelf, {[hash]: {...record, chunk: loose}})},
    {...good, changes: good.changes.set(shelf, {[hash]: {...record, last_op: 99}})},
    {...good, changes: good.changes.set(shelf, {[hash]: {...record, reach: [0, record.last_op]}})},
    {...good, seqs: [1, 2]},
    {...good, last_ops: [1, 1]},
    {...good, actors: [TWO, ONE]},
    {...good, actors: [ONE, TWO, THREE]},
    {...good, totals: {}},
    {...good, items: base.state.items},
    {...good, fields: base.state.fields.set(0, {})},
    {...good, values: base.state.values},
    {...good, next: {}},
    {...good, views: {[0]: [[]]}},
    {...good, views: {object: [[]] for {key: object} in good.views}},
  ]
  for i in range(broken.len()) {
    assert replica.validate(broken[i]) is Err(_), f"state {i}"
  }
}

test a_document_is_kept_as_a_file {
  let base = replica.edit(replica.empty(), ONE, plan(), 0)?
  let next = replica.edit(base.state, TWO, [.Put(key("count"), .Increment(1))], 0)?
  let data = replica.save(next.state)?
  assert replica.show(replica.load(data)?) == replica.show(next.state)
  assert replica.load(b"")? == replica.empty()
  # The changes may stand in any order, and more than once.
  let turned = replica.load(bytes.concat([next.change, base.change, next.change]))?
  assert replica.objects(turned) == replica.objects(next.state)

  let document = bytes.concat([data[0..8], b"\0", data[9..]])
  for {key: reason, value: bad} in {
    ["missing dependency"]: next.change,
    ["truncated change"]: data[0..data.len() - 1],
    ["truncated change header"]: bytes.concat([data, b"\x85oJ\x83"]),
    ["invalid change magic"]: bytes.concat([data, b"0123456789"]),
    ["unsupported chunk type"]: document,
  } {
    if let Err(problem) = replica.load(bad) {
      assert reason in problem.message, problem.message
    } else {
      fail reason
    }
  }
}
