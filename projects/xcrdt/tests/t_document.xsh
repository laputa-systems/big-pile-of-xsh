use document

test concurrent_writes_converge {
  let a = document.Write(actor: 1, counter: 1, value: "first", predecessors: [])
  let b = document.Write(actor: 2, counter: 1, value: "second", predecessors: [])
  let ab = document.apply(document.apply(document.empty(), a)?, b)?
  let ba = document.apply(document.apply(document.empty(), b)?, a)?
  assert document.winner(ab) == b
  assert document.winner(ba) == b
  assert document.conflicts(ab).len() == 2
  assert a in document.conflicts(ab)
  assert b in document.conflicts(ba)
  assert document.apply(ab, a)? == ab
}

test reject_invalid_and_conflicting_ids {
  let a = document.Write(actor: 1, counter: 1, value: "first", predecessors: [])
  let invalid = document.Write(actor: 1, counter: 0, value: "bad", predecessors: [])
  let conflicting = document.Write(actor: 1, counter: 1, value: "other", predecessors: [])
  assert document.apply(document.empty(), invalid) is Err(_)
  assert document.apply(document.apply(document.empty(), a)?, conflicting) is Err(_)
}

test overwrite_requires_predecessor {
  let a = document.Write(actor: 1, counter: 1, value: "first", predecessors: [])
  let b = document.Write(actor: 2, counter: 2, value: "new", predecessors: [document.Id(actor: 1, counter: 1)])
  let ab = document.apply(document.apply(document.empty(), a)?, b)?
  assert document.apply(document.empty(), b) is Err(_)
  assert document.conflicts(ab) == [b]
  assert document.winner(ab) == b
  let invalid = document.Write(actor: 1, counter: 1, value: "bad", predecessors: [document.Id(actor: 1, counter: 1)])
  assert document.apply(document.empty(), invalid) is Err(_)
  let id = document.Id(actor: 1, counter: 1)
  let repeated = document.Write(actor: 2, counter: 2, value: "new", predecessors: [id, id])
  assert document.apply(document.apply(document.empty(), a)?, repeated) is Err(_)
}

test document_limit_preserves_idempotence {
  var doc = document.empty()
  var actor = 0
  while actor < 256 {
    doc = document.apply(doc, document.Write(actor:, counter: 1, value: "x", predecessors: []))?
    actor = actor + 1
  }

  let existing = document.Write(actor: 0, counter: 1, value: "x", predecessors: [])
  let extra = document.Write(actor: 0, counter: 2, value: "x", predecessors: [])
  assert document.apply(doc, existing)? == doc
  assert document.apply(doc, extra) is Err(_)
}

test write_limits_reject_excess {
  var value = ""
  while value.byte_len() < 4097 {
    value = value + "x"
  }

  let oversized = document.Write(actor: 1, counter: 1, value:, predecessors: [])
  assert document.apply(document.empty(), oversized) is Err(_)
  var predecessors: List[document.Id] = []
  while predecessors.len() < 17 {
    predecessors = predecessors + [document.Id(actor: 1, counter: 1)]
  }

  let excessive = document.Write(actor: 2, counter: 2, value: "x", predecessors:)
  assert document.apply(document.empty(), excessive) is Err(_)
}

test causal_branch_overwrites {
  let a = document.Write(actor: 1, counter: 1, value: "base", predecessors: [])
  let b = document.Write(actor: 2, counter: 1, value: "other", predecessors: [])
  let left = document.Write(actor: 1, counter: 2, value: "left", predecessors: [document.Id(actor: 1, counter: 1)])
  let right = document.Write(actor: 2, counter: 2, value: "right", predecessors: [document.Id(actor: 2, counter: 1)])
  var ab = document.apply(document.apply(document.empty(), a)?, b)?
  ab = document.apply(ab, left)?
  ab = document.apply(ab, right)?
  var ba = document.apply(document.apply(document.empty(), b)?, a)?
  ba = document.apply(ba, right)?
  ba = document.apply(ba, left)?
  let first = document.conflicts(ab)
  let second = document.conflicts(ba)
  assert first.len() == 2
  assert second.len() == 2
  assert left in first
  assert right in first
  assert left in second
  assert right in second
  assert a not in first
  assert b not in first
  assert document.winner(ab) == right
  assert document.winner(ba) == right
  let merged = document.Write(
    actor: 3,
    counter: 3,
    value: "merged",
    predecessors: [document.Id(actor: 1, counter: 2), document.Id(actor: 2, counter: 2)],
  )
  let both = document.apply(ab, merged)?
  assert document.conflicts(both) == [merged]
  assert document.winner(both) == merged
}

test overwrite_resolves_only_named_branch {
  let a = document.Write(actor: 1, counter: 1, value: "a", predecessors: [])
  let b = document.Write(actor: 2, counter: 1, value: "b", predecessors: [])
  let left = document.Write(actor: 1, counter: 2, value: "left", predecessors: [document.Id(actor: 1, counter: 1)])
  var doc = document.apply(document.apply(document.empty(), a)?, b)?
  doc = document.apply(doc, left)?
  let visible = document.conflicts(doc)
  assert visible.len() == 2
  assert left in visible
  assert b in visible
  assert a not in visible
  assert document.winner(doc) == left
  let resolved = document.Write(
    actor: 3,
    counter: 3,
    value: "resolved",
    predecessors: [document.Id(actor: 1, counter: 2), document.Id(actor: 2, counter: 1)],
  )
  let final = document.apply(doc, resolved)?
  assert document.conflicts(final) == [resolved]
  assert document.winner(final) == resolved
}

test conflict_resolution_orders_by_counter_then_actor {
  let a = document.Write(actor: 1, counter: 1, value: "a", predecessors: [])
  let b = document.Write(actor: 2, counter: 1, value: "b", predecessors: [])
  let c = document.Write(actor: 3, counter: 1, value: "c", predecessors: [])
  let doc = document.apply(document.apply(document.apply(document.empty(), a)?, b)?, c)?
  assert document.conflicts(doc).len() == 3
  assert document.winner(doc) == c
  let bumped = document.Write(actor: 1, counter: 2, value: "a2", predecessors: [document.Id(actor: 1, counter: 1)])
  let split = document.apply(doc, bumped)?
  let visible = document.conflicts(split)
  assert visible.len() == 3
  assert bumped in visible
  assert b in visible
  assert c in visible
  assert a not in visible
  assert document.winner(split) == bumped
}

test replay_is_idempotent_and_order_independent {
  let a = document.Write(actor: 1, counter: 1, value: "base", predecessors: [])
  let b = document.Write(actor: 2, counter: 1, value: "other", predecessors: [])
  let left = document.Write(actor: 1, counter: 2, value: "left", predecessors: [document.Id(actor: 1, counter: 1)])
  let right = document.Write(actor: 2, counter: 2, value: "right", predecessors: [document.Id(actor: 2, counter: 1)])
  var doc = document.empty()
  for write in [a, b, left, right] {
    doc = document.apply(doc, write)?
  }

  let before = doc
  let expected = document.conflicts(doc)
  for write in [a, b, left, right] {
    doc = document.apply(doc, write)?
  }

  assert doc == before
  assert document.conflicts(doc) == expected
  assert document.winner(doc) == right
  let merged = document.Write(
    actor: 3,
    counter: 3,
    value: "merged",
    predecessors: [document.Id(actor: 1, counter: 2), document.Id(actor: 2, counter: 2)],
  )
  doc = document.apply(doc, merged)?
  doc = document.apply(doc, a)?
  doc = document.apply(doc, left)?
  assert document.conflicts(doc) == [merged]
  assert document.winner(doc) == merged
  var other = document.empty()
  for write in [b, right, a, left] {
    other = document.apply(other, write)?
  }

  let visible = document.conflicts(other)
  assert visible.len() == 2
  assert left in visible
  assert right in visible
  assert document.winner(other) == right
}

test reject_invalid_causal_histories {
  let a = document.Write(actor: 1, counter: 1, value: "a", predecessors: [])
  let b = document.Write(actor: 2, counter: 2, value: "b", predecessors: [document.Id(actor: 1, counter: 1)])
  let c = document.Write(actor: 1, counter: 3, value: "c", predecessors: [document.Id(actor: 2, counter: 2)])
  let base = document.apply(document.apply(document.apply(document.empty(), a)?, b)?, c)?
  let equal_counter = document.Write(
    actor: 3,
    counter: 3,
    value: "bad",
    predecessors: [document.Id(actor: 1, counter: 3)],
  )
  assert document.apply(base, equal_counter) is Err(_)
  let higher_counter = document.Write(
    actor: 3,
    counter: 2,
    value: "bad",
    predecessors: [document.Id(actor: 1, counter: 3)],
  )
  assert document.apply(base, higher_counter) is Err(_)
  let self_predecessor = document.Write(
    actor: 3,
    counter: 4,
    value: "bad",
    predecessors: [document.Id(actor: 3, counter: 4)],
  )
  assert document.apply(base, self_predecessor) is Err(_)
  let missing = document.Write(actor: 3, counter: 4, value: "bad", predecessors: [document.Id(actor: 2, counter: 1)])
  assert document.apply(base, missing) is Err(_)
  let duplicate = document.Write(
    actor: 3,
    counter: 4,
    value: "bad",
    predecessors: [document.Id(actor: 1, counter: 3), document.Id(actor: 1, counter: 3)],
  )
  assert document.apply(base, duplicate) is Err(_)
  let invalid_actor_low = document.Write(
    actor: 3,
    counter: 4,
    value: "bad",
    predecessors: [document.Id(actor: -1, counter: 1)],
  )
  assert document.apply(base, invalid_actor_low) is Err(_)
  let invalid_actor_high = document.Write(
    actor: 3,
    counter: 4,
    value: "bad",
    predecessors: [document.Id(actor: 256, counter: 1)],
  )
  assert document.apply(base, invalid_actor_high) is Err(_)
  let nonpositive_counter = document.Write(
    actor: 3,
    counter: 4,
    value: "bad",
    predecessors: [document.Id(actor: 1, counter: 0)],
  )
  assert document.apply(base, nonpositive_counter) is Err(_)
  assert document.conflicts(base) == [c]
  let valid = document.Write(actor: 3, counter: 4, value: "ok", predecessors: [document.Id(actor: 1, counter: 3)])
  let accepted = document.apply(base, valid)?
  assert document.conflicts(accepted) == [valid]
  assert document.winner(accepted) == valid
}
