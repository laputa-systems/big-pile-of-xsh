##! List creation and insertion export. Expected bytes are the fixtures that
##! reference/generate.cjs wrote with Automerge 3.6.0.
use change
use document

const NOW = 1760000000
const PARENT = "abababababababababababababababababababababababababababababababab"
const EARLIER = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

proc fixture(root: Path, name: Str) -> Result[Bytes] {
  (root / "fixtures/changes" / name).read_bytes()?
}

pure spec(operation: change.Operation, actor = 5, seq = 1, dependencies: List[Str] = []) -> change.OperationSpec {
  {actor: actor, seq: seq, timestamp: NOW, dependencies: dependencies, operation: operation}
}

pure inserts(
  object: document.Id,
  items: List[document.ListInsert],
  seq = 2,
  dependencies = [PARENT],
) -> change.OperationSpec {
  spec(.InsertValues(change.ListEdits(object:, inserts: items)), seq:, dependencies:)
}

pure item(counter: Int, after: document.Id?, value = "v", actor = 5) -> document.ListInsert {
  {actor: actor, counter: counter, after: after, value: value}
}

test local_list_changes_match_reference_bytes { |ctx|
  let create = fixture(ctx.core_dir, "list_create.bin")?
  let left = fixture(ctx.core_dir, "list_left.bin")?
  let right = fixture(ctx.core_dir, "list_right.bin")?
  let after = fixture(ctx.core_dir, "list_after.bin")?
  let base = change.create_list(change.empty(), 5, "items", NOW)?
  assert base.change == create
  assert base.state == change.import_change(change.empty(), create)?
  # Actor 6 inserts at the head while actor 5's insertions are not yet known.
  let branch = change.insert_at(base.state, 6, "items", 0, ["b1"], NOW)?
  assert branch.change == right
  assert branch.state == change.import_change(base.state, right)?
  # Actor 7 sees both branches and inserts after the first element.
  let merged = change.import_changes(base.state, [left, right])?
  let branches = [change.decode(left)?.hash, change.decode(right)?.hash] |> sort
  assert change.heads(merged) == branches
  let tail = change.insert_at(merged, 7, "items", 1, ["tail"], NOW)?
  assert tail.change == after
  assert change.list_values(tail.state, "items") == ["a2", "tail", "b1", "a1"]
  assert change.heads(tail.state) == [change.decode(after)?.hash]
}

test decoded_operations_encode_to_the_same_bytes { |ctx|
  let names = [
    "list_create.bin",
    "list_left.bin",
    "list_right.bin",
    "list_after.bin",
    "single_first.bin",
    "multi.bin",
    "branch_right.bin",
    "blank.bin",
  ]
  for name in names {
    let original = fixture(ctx.core_dir, name)?
    let {operation, actor, seq, dependencies} = change.decode(original)?
    assert change.encode_operation(spec(operation, actor:, seq:, dependencies:))? == original
  }
}

test unordered_delivery_converges { |ctx|
  let create = fixture(ctx.core_dir, "list_create.bin")?
  let left = fixture(ctx.core_dir, "list_left.bin")?
  let right = fixture(ctx.core_dir, "list_right.bin")?
  let after = fixture(ctx.core_dir, "list_after.bin")?
  let ordered = change.import_changes(change.empty(), [create, left, right, after])?
  for order in [
    [after, right, left, create],
    [after, after, left, create, right, left],
    [right, create, after, left, create],
  ] {
    let delivery = change.import_unordered(change.empty(), order)?
    assert delivery.pending == []
    assert change.heads(delivery.state) == change.heads(ordered)
    assert document.list_order(change.list(delivery.state, "items")) == document.list_order(
      change.list(ordered, "items"),
    )
  }

  # Held changes come back once each and apply when their dependencies come.
  let early = change.import_unordered(change.empty(), [after, right, after])?
  assert early.state == change.empty()
  assert early.pending == [after, right]
  let partial = change.import_unordered(early.state, [@early.pending, create])?
  assert partial.pending == [after]
  assert change.list_values(partial.state, "items") == ["b1"]
  let complete = change.import_unordered(partial.state, [@partial.pending, left])?
  assert complete.pending == []
  assert change.list_values(complete.state, "items") == ["a2", "tail", "b1", "a1"]
  # Only an absent dependency holds a change back.
  let first = fixture(ctx.core_dir, "single_first.bin")?
  let blank = fixture(ctx.core_dir, "blank.bin")?
  assert change.import_unordered(change.empty(), [first, blank]) is Err(_)
  assert change.import_unordered(change.empty(), [first, first[..20]]) is Err(_)
  assert change.import_unordered(change.empty(), [first for _ in range(4097)]) is Err(_)
}

test local_list_changes_check_their_arguments {
  let empty = change.empty()
  assert change.create_list(empty, -1, "items", NOW) is Err(_)
  assert change.create_list(empty, 256, "items", NOW) is Err(_)
  assert change.create_list(empty, 5, "k".repeat(4097)?, NOW) is Err(_)
  let base = change.create_list(empty, 5, "items", NOW)?.state
  assert change.create_list(base, 6, "items", NOW) is Err(_)
  let scalar = change.import_change(empty, change.encode_first(1, "x", "v", NOW)?)?
  assert change.create_list(scalar, 5, "x", NOW) is Err(_)
  assert change.insert_at(base, 5, "other", 0, ["v"], NOW) is Err(_)
  assert change.insert_at(scalar, 5, "x", 0, ["v"], NOW) is Err(_)
  assert change.insert_at(base, 5, "items", 0, [], NOW) is Err(_)
  assert change.insert_at(base, 5, "items", -1, ["v"], NOW) is Err(_)
  assert change.insert_at(base, 5, "items", 1, ["v"], NOW) is Err(_)
  assert change.insert_at(base, 256, "items", 0, ["v"], NOW) is Err(_)
  assert change.insert_at(base, 5, "items", 0, ["v".repeat(4097)?], NOW) is Err(_)
  assert change.insert_at(base, 5, "items", 0, ["v" for _ in range(257)], NOW) is Err(_)
  let full = change.insert_at(base, 5, "items", 0, ["v" for _ in range(256)], NOW)?.state
  assert change.list_values(full, "items").len() == 256
  assert change.insert_at(full, 5, "items", 0, ["v"], NOW) is Err(_)
}

test encoder_rejects_records_built_wrongly {
  let list = document.Id(actor: 3, counter: 4)
  let element = document.Id(actor: 3, counter: 5)
  let good = [item(6, element), item(7, document.Id(actor: 5, counter: 6))]
  assert change.encode_operation(inserts(list, good)) is Ok(_)
  let creation = change.ListCreation("k", document.Id(actor: 5, counter: 1))
  assert change.encode_operation(spec(.MakeList(creation))) is Ok(_)
  for bad in [
    # Creation by another actor, without a counter or past Automerge's limit.
    spec(.MakeList(change.ListCreation("k", document.Id(actor: 6, counter: 1)))),
    spec(.MakeList(change.ListCreation("k", document.Id(actor: 5, counter: 0)))),
    spec(.MakeList(change.ListCreation("k", document.Id(actor: 5, counter: document.MAX_COUNTER + 1)))),
    spec(.MakeList(creation), actor: 300),
    spec(.MakeList(creation), seq: 0),
    spec(.MakeList(creation), seq: 2),
    # Dependencies that are repeated, unsorted, short or not lowercase hex.
    inserts(list, good, dependencies: [PARENT, PARENT]),
    inserts(list, good, dependencies: [PARENT, EARLIER]),
    inserts(list, good, dependencies: ["ab"]),
    inserts(list, good, dependencies: [PARENT.upper()]),
    inserts(list, good, dependencies: []),
    # Insertions that are absent, misnumbered or made by another actor.
    inserts(list, []),
    inserts(list, [item(6, element), item(8, element)]),
    inserts(list, [item(6, element), item(6, element)]),
    inserts(list, [item(6, element, actor: 6)]),
    inserts(list, [item(document.MAX_COUNTER, null), item(document.MAX_COUNTER + 1, null)]),
    inserts(list, [item(6 + i, null) for i in range(257)]),
    inserts(list, [item(6, null, value: "v".repeat(4097)?)]),
    # A list or a parent that is not older than its use.
    inserts(document.Id(actor: 3, counter: 6), [item(6, null)]),
    inserts(document.Id(actor: 3, counter: 0), [item(6, null)]),
    inserts(document.Id(actor: 256, counter: 4), [item(6, null)]),
    inserts(list, [item(6, document.Id(actor: 5, counter: 6))]),
    inserts(list, [item(6, document.Id(actor: 3, counter: 7))]),
    inserts(list, [item(6, list)]),
    inserts(list, [item(6, document.Id(actor: -1, counter: 5))]),
  ] {
    assert change.encode_operation(bad) is Err(_)
  }
}

test exported_references_still_need_history {
  let base = change.create_list(change.empty(), 5, "items", NOW)?.state
  let {state} = change.insert_at(base, 6, "items", 0, ["a"], NOW)?
  let object = document.Id(actor: 5, counter: 1)
  let present = document.Id(actor: 6, counter: 2)
  let valid = inserts(object, [item(3, present)], dependencies: change.heads(state))
  assert change.import_change(state, change.encode_operation(valid)?) is Ok(_)
  for operation in [
    # A parent nobody inserted, a list nobody made and a parent the
    # dependencies do not cover. The last one also reuses counter 2.
    inserts(object, [item(4, document.Id(actor: 6, counter: 3))], dependencies: change.heads(state)),
    inserts(document.Id(actor: 6, counter: 1), [item(3, null)], dependencies: change.heads(state)),
    inserts(object, [item(3, present)], dependencies: change.heads(base)),
    inserts(object, [item(2, null)], dependencies: change.heads(state)),
  ] {
    let encoded = change.encode_operation(operation)?
    assert change.import_change(state, encoded) is Err(_)
    assert change.import_unordered(state, [encoded]) is Err(_)
  }
}

test invalid_states_are_reported {
  let base = change.create_list(change.empty(), 5, "items", NOW)?.state
  let first = change.insert_at(base, 6, "items", 0, ["a", "b"], NOW)?
  let scalar = change.encode_first(1, "x", "v", NOW)?
  let good = change.import_change(first.state, scalar)?
  let next = change.insert_at(good, 5, "items", 0, ["c"], NOW)?
  assert change.validate(good)? == good
  let hash = change.decode(first.change)?.hash
  let record = good.changes.get(hash)?
  let entries = change.list(good, "items").inserts
  let write = change.register(good, "x").writes[0]
  let absent = "00".repeat(32)?
  let broken: List[change.State] = [
    {...good, heads: []},
    {...good, heads: [absent]},
    {...good, changes: {}},
    {...good, changes: good.changes.set(hash, {...record, seq: 2})},
    {...good, changes: good.changes.set(hash, {...record, actor: 7})},
    {...good, changes: good.changes.set(hash, {...record, start_op: 1})},
    {...good, changes: good.changes.set(hash, {...record, op_count: 3})},
    {...good, changes: good.changes.set(hash, {...record, op_count: 0})},
    {...good, changes: good.changes.set(hash, {...record, key: "x"})},
    {...good, changes: good.changes.set(hash, {...record, dependencies: [absent]})},
    {...good, changes: good.changes.set("not a hash", record)},
    {...good, actor_seqs: {}},
    {...good, actor_seqs: good.actor_seqs.set("9:1", hash)},
    {...good, actor_latest: good.actor_latest.set("6", 2)},
    {...good, lists: {}},
    {...good, lists: good.lists.set("more", document.empty_list())},
    {...good, lists: good.lists.set("items", document.ListDocument([entries[1], entries[0]]))},
    {...good, lists: good.lists.set("items", document.ListDocument([entries[0], entries[0]]))},
    {...good, lists: good.lists.set("items", document.ListDocument([entries[0]]))},
    {...good, list_objects: {}},
    {...good, list_objects: {["5:1"]: hash}},
    {...good, list_inserts: {}},
    {...good, list_inserts: good.list_inserts.set("6:2", absent)},
    {...good, registers: {}},
    {...good, registers: good.registers.set("items", document.Document([write]))},
    {...good, registers: good.registers.set("y", document.Document([write]))},
    {...good, registers: good.registers.set("x", document.Document([{...write, actor: 2}]))},
  ]
  for bad in broken {
    assert change.validate(bad) is Err(_)
    assert change.import_change(bad, next.change) is Err(_)
    assert change.import_unordered(bad, []) is Err(_)
    assert change.create_list(bad, 8, "new", NOW) is Err(_)
    assert change.insert_at(bad, 8, "items", 0, ["v"], NOW) is Err(_)
  }
}

test operation_counters_stop_at_the_reference_limit {
  let top = document.MAX_COUNTER
  let last = document.Write(actor: 1, counter: top, value: "v", predecessors: [])
  let edits = change.ScalarEdits("x", [last])
  let chunk = change.encode_operation(spec(.SetValues(edits), actor: 1))?
  let state = change.import_change(change.empty(), chunk)?
  assert document.winner(change.register(state, "x")) == last
  assert change.create_list(state, 1, "items", NOW) is Err(_)
  let over = change.ScalarEdits("x", [{...last, counter: top + 1}])
  assert change.encode_operation(spec(.SetValues(over), actor: 1)) is Err(_)
}
