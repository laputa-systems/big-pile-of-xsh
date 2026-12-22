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

test local_updates_and_deletions_match_reference_bytes { |ctx|
  let create = fixture(ctx.core_dir, "list_create.bin")?
  let left = fixture(ctx.core_dir, "list_left.bin")?
  let right = fixture(ctx.core_dir, "list_right.bin")?
  let update = fixture(ctx.core_dir, "list_update.bin")?
  let delete = fixture(ctx.core_dir, "list_delete.bin")?
  let mixed = fixture(ctx.core_dir, "list_mixed.bin")?
  let base = change.import_changes(change.empty(), [create, left, right])?
  assert change.edit_list(base, 8, "items", [.Update(1, "b8")], NOW)?.change == update
  assert change.edit_list(base, 9, "items", [.Update(1, "b9"), .Delete(0, 1)], NOW)?.change == delete
  # Both replicas updated the element 2@06. Either arrival order keeps both
  # values, and the higher operation id is the one shown.
  for order in [[update, delete], [delete, update], [delete, update, delete]] {
    let state = change.import_changes(base, order)?
    assert document.list_elements(change.list(state, "items")) == [
      document.ListElement(
        document.Id(actor: 6, counter: 2),
        [
          document.ListValue(actor: 8, counter: 4, value: "b8"),
          document.ListValue(actor: 9, counter: 4, value: "b9"),
        ],
      ),
      document.ListElement(
        document.Id(actor: 5, counter: 2),
        [
          document.ListValue(actor: 5, counter: 2, value: "a1"),
        ],
      ),
    ]
    assert change.list_values(state, "items") == ["b9", "a1"]
    let actions: List[change.ListAction] = [.Update(0, "both"), .Insert(1, ["", "new"]), .Delete(3, 1)]
    let resolved = change.edit_list(state, 1, "items", actions, NOW)?
    assert resolved.change == mixed
    assert change.list_values(resolved.state, "items") == ["both", "", "new"]
    assert change.import_change(resolved.state, mixed)? == resolved.state
  }
}

test concurrent_update_survives_deletion {
  let base = change.create_list(change.empty(), 1, "items", NOW)?.state
  let shared = change.insert_at(base, 1, "items", 0, ["a", "b"], NOW)?.state
  let update = change.edit_list(shared, 2, "items", [.Update(0, "A")], NOW)?.change
  let delete = change.edit_list(shared, 3, "items", [.Delete(0, 2)], NOW)?
  assert change.list_values(delete.state, "items") == []
  assert change.list_values(change.import_changes(shared, [update, delete.change])?, "items") == ["A"]
  assert change.list_values(change.import_change(delete.state, update)?, "items") == ["A"]
  # A deleted element keeps its place for what was inserted after it.
  let tail = change.insert_at(shared, 4, "items", 1, ["x"], NOW)?.change
  assert change.list_values(change.import_change(delete.state, tail)?, "items") == ["x"]
}

test local_updates_and_deletions_check_their_arguments {
  let base = change.create_list(change.empty(), 5, "items", NOW)?.state
  let state = change.insert_at(base, 5, "items", 0, ["a", "b"], NOW)?.state
  let refused: List[List[change.ListAction]] = [
    [],
    [.Update(0, "a")],
    [.Update(2, "v")],
    [.Update(-1, "v")],
    [.Update(0, "v".repeat(4097)?)],
    [.Delete(0, 0)],
    [.Delete(0, 3)],
    [.Delete(0, -1)],
    [.Delete(-1, 1)],
    [.Delete(2, 1)],
    [.Delete(0, 9223372036854775807)],
    [.Delete(0, 2), .Update(0, "v")],
  ]
  for actions in refused {
    assert change.edit_list(state, 5, "items", actions, NOW) is Err(_)
  }

  assert change.edit_list(state, 5, "other", [.Delete(0, 1)], NOW) is Err(_)
  # An update that changes nothing makes no operation, as in Automerge.
  let same = change.edit_list(state, 5, "items", [.Update(0, "a"), .Update(1, "c")], NOW)?
  assert change.decode(same.change)?.op_count == 1
}

test decoded_operations_encode_to_the_same_bytes { |ctx|
  let names = [
    "list_create.bin",
    "list_left.bin",
    "list_right.bin",
    "list_after.bin",
    "list_update.bin",
    "list_delete.bin",
    "list_mixed.bin",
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

pure shaped(edits: change.ListEdits) -> change.OperationSpec {
  spec(.InsertValues(edits), seq: 2, dependencies: [PARENT])
}

test encoder_rejects_edits_built_wrongly {
  let list = document.Id(actor: 3, counter: 4)
  let element = document.Id(actor: 3, counter: 5)
  let own = document.Id(actor: 5, counter: 6)
  let edit = document.ListEdit(actor: 5, counter: 7, element:, value: "v", predecessors: [element])
  let first = item(6, element)
  let good = change.ListEdits(object: list, inserts: [first], edits: [edit])
  assert change.encode_operation(shaped(good)) is Ok(_)
  assert change.encode_operation(shaped({...good, edits: [{...edit, value: null}]})) is Ok(_)
  assert change.encode_operation(shaped({...good, edits: [{...edit, element: own, predecessors: [own]}]})) is Ok(_)
  for bad in [
    {...edit, counter: 6},
    {...edit, counter: 8},
    {...edit, actor: 6},
    {...edit, value: "v".repeat(4097)?},
    {...edit, element: list},
    {...edit, element: document.Id(actor: 5, counter: 7)},
    {...edit, element: document.Id(actor: 256, counter: 5)},
    {...edit, predecessors: []},
    {...edit, predecessors: [element, element]},
    {...edit, predecessors: [own, element]},
    {...edit, predecessors: [document.Id(actor: 5, counter: 7)]},
    {...edit, predecessors: [document.Id(actor: -1, counter: 5)]},
    {...edit, predecessors: [document.Id(actor:, counter: 5) for actor in range(17)]},
  ] {
    assert change.encode_operation(shaped({...good, edits: [bad]})) is Err(_)
  }
}

test list_documents_built_wrongly_are_reported {
  let element = document.Id(actor: 1, counter: 1)
  let other = document.Id(actor: 1, counter: 2)
  let elements = [item(1, null, actor: 1), item(2, element, actor: 1)]
  let update = document.ListEdit(actor: 1, counter: 3, element:, value: "u", predecessors: [element])
  let removal = document.ListEdit(actor: 2, counter: 3, element:, value: null, predecessors: [element])
  let later = document.ListEdit(
    actor: 1,
    counter: 4,
    element:,
    value: "w",
    predecessors: [document.Id(actor: 1, counter: 3)],
  )
  let good = document.ListDocument(inserts: elements, edits: [update, removal, later])
  assert document.list_apply_all(good, elements, [later])? == good
  assert document.list_values(good) == ["w", "v"]
  let broken: List[List[document.ListEdit]] = [
    [later, update],
    [update, update],
    [update, {...later, counter: 3}],
    [{...update, counter: 2}],
    [{...update, element: other}],
    [{...update, element: document.Id(actor: 9, counter: 1)}],
    [{...update, predecessors: []}],
    [{...update, predecessors: [element, element]}],
    [{...update, predecessors: [document.Id(actor: 9, counter: 1)]}],
    [{...update, predecessors: [document.Id(actor: 1, counter: 3)]}],
    [{...update, counter: document.MAX_COUNTER + 1}],
    [{...update, value: "v".repeat(4097)?}],
    # A deletion leaves nothing to replace.
    [removal, {...later, predecessors: [document.Id(actor: 2, counter: 3)]}],
  ]
  for edits in broken {
    assert document.list_apply_all(document.ListDocument(inserts: elements, edits:), []) is Err(_)
    if edits != [update, update] {
      # The same edit twice in one delivery is a repeat, not a broken document.
      assert document.list_apply_all(document.ListDocument(elements), [], edits) is Err(_)
    }
  }

  # Reading a broken document ends and shows only what has a place in it.
  let loops = [
    item(5, document.Id(actor: 5, counter: 6)),
    item(6, document.Id(actor: 5, counter: 5)),
    item(7, null, value: "kept"),
    item(7, null, value: "repeated"),
    item(-1, null),
  ]
  assert document.list_values(document.ListDocument(inserts: loops, edits: [update])) == ["kept"]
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

test invalid_states_are_reported { |ctx|
  let base = change.create_list(change.empty(), 5, "items", NOW)?.state
  let first = change.insert_at(base, 6, "items", 0, ["a", "b"], NOW)?
  let scalar = change.encode_first(1, "x", "v", NOW)?
  let good = change.import_change(first.state, scalar)?
  let edited = change.edit_list(good, 6, "items", [.Update(0, "c")], NOW)?.state
  assert change.validate(edited)? == edited
  let next = change.insert_at(good, 5, "items", 0, ["c"], NOW)?
  assert change.validate(good)? == good
  let hash = change.decode(first.change)?.hash
  let record = good.changes.get(hash)?
  let entries = change.list(good, "items").inserts
  let write = change.register(good, "x").writes[0]
  # States whose parts agree, but where a change refers to something that its
  # dependencies do not lead to: a list, a value it replaces, and its own history.
  let created = change.heads(base)[0]
  let scalar_hash = change.decode(scalar)?.hash
  let branches = [
    fixture(ctx.core_dir, f"{name}.bin")?
    for name in ["single_first", "single_second", "branch_left", "branch_right", "resolved"]
  ]
  let covered = change.import_changes(change.empty(), branches)?
  let over_hash = change.heads(covered)[0]
  let over_record = covered.changes.get(over_hash)?
  let own = change.import_changes(change.empty(), [scalar, change.encode_overwrite(scalar, 1, "w", NOW)?])?
  let own_hash = change.heads(own)[0]
  let loose_own = document.Document(
    [
      document.Write(actor: 1, counter: 1, value: "v", predecessors: []),
      document.Write(actor: 1, counter: 2, value: "w", predecessors: []),
    ],
  )
  let second = change.encode_first(3, "y", "v", NOW)?
  let second_hash = change.decode(second)?.hash
  let with_second = change.import_change(own, second)?
  let absent = "00".repeat(32)?
  let broken: List[change.State] = [
    {
      ...good,
      changes: good.changes.set(hash, {...record, dependencies: [scalar_hash]}),
      heads: [
        created,
        hash,
      ] |> sort,
    },
    {
      ...covered,
      changes: covered.changes.set(over_hash, {...over_record, dependencies: []}),
      heads: [
        scalar_hash,
        over_hash,
      ] |> sort,
    },
    {
      ...with_second,
      registers: with_second.registers.set("x", loose_own),
      changes: with_second.changes.set(own_hash, {...own.changes.get(own_hash)?, dependencies: [second_hash]}),
      heads: [
        scalar_hash,
        own_hash,
      ] |> sort,
    },
    {
      ...good,
      heads: [],
    },
    {
      ...good,
      heads: [
        absent,
      ],
    },
    {
      ...good,
      changes: {},
    },
    {
      ...good,
      changes: good.changes.set(hash, {...record, seq: 2}),
    },
    {
      ...good,
      changes: good.changes.set(hash, {...record, actor: 7}),
    },
    {
      ...good,
      changes: good.changes.set(hash, {...record, start_op: 1}),
    },
    {
      ...good,
      changes: good.changes.set(hash, {...record, op_count: 3}),
    },
    {
      ...good,
      changes: good.changes.set(hash, {...record, op_count: 0}),
    },
    {
      ...good,
      changes: good.changes.set(hash, {...record, key: "x"}),
    },
    {
      ...good,
      changes: good.changes.set(hash, {...record, dependencies: [absent]}),
    },
    {
      ...good,
      changes: good.changes.set("not a hash", record),
    },
    {
      ...good,
      actor_seqs: {},
    },
    {
      ...good,
      actor_seqs: good.actor_seqs.set("9:1", hash),
    },
    {
      ...good,
      actor_latest: good.actor_latest.set("6", 2),
    },
    {
      ...good,
      lists: {},
    },
    {
      ...good,
      lists: good.lists.set("more", document.empty_list()),
    },
    {
      ...good,
      lists: good.lists.set("items", document.ListDocument([entries[1], entries[0]])),
    },
    {
      ...good,
      lists: good.lists.set("items", document.ListDocument([entries[0], entries[0]])),
    },
    {
      ...good,
      lists: good.lists.set("items", document.ListDocument([entries[0]])),
    },
    {
      ...good,
      list_objects: {},
    },
    {
      ...good,
      list_objects: {
        ["5:1"]: hash,
      },
    },
    {
      ...good,
      list_inserts: {},
    },
    {
      ...good,
      list_inserts: good.list_inserts.set("6:2", absent),
    },
    {
      ...edited,
      list_edits: {},
    },
    {
      ...edited,
      list_edits: edited.list_edits.set("6:4", hash),
    },
    {
      ...edited,
      lists: good.lists,
    },
    {
      ...good,
      list_edits: edited.list_edits,
    },
    {
      ...good,
      registers: {},
    },
    {
      ...good,
      registers: good.registers.set("items", document.Document([write])),
    },
    {
      ...good,
      registers: good.registers.set("y", document.Document([write])),
    },
    {
      ...good,
      registers: good.registers.set("x", document.Document([{...write, actor: 2}])),
    },
  ]
  for bad in broken {
    assert change.validate(bad) is Err(_)
    assert change.import_change(bad, next.change) is Err(_)
    assert change.import_unordered(bad, []) is Err(_)
    assert change.create_list(bad, 8, "new", NOW) is Err(_)
    assert change.insert_at(bad, 8, "items", 0, ["v"], NOW) is Err(_)
  }
}

# Automerge 3.6.0 made these bytes with the same edits.
test updating_to_the_shown_value_deletes_what_conflicts_with_it {
  let created = change.create_list(change.empty(), 1, "l", 0)?
  let base = change.insert_at(created.state, 1, "l", 0, ["z"], 0)?.state
  let left = change.edit_list(base, 2, "l", [.Update(0, "x")], 0)?
  let right = change.edit_list(base, 3, "l", [.Update(0, "y")], 0)?
  let both = change.import_change(left.state, right.change)?
  let {state, change: made} = change.edit_list(both, 4, "l", [.Update(0, "y")], 0)?
  assert made.hex() == "856f4a83177f96310174021f792103bae03d20d16e85444e1eb968e0f33b5d780fea59859776236c53c01e26f41f46336607afbf251767ea5e1d7b88fc5dfcc066127b776af6035413487b01040104000002010101020a01020202110213023401420256027002710273027f017f017f017f02017f037f007f017f027f03"
  assert change.list_values(state, "l") == ["y"]
  assert change.edit_list(state, 4, "l", [.Update(0, "y")], 0) is Err(_)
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
