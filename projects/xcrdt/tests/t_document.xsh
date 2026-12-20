use src.document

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
