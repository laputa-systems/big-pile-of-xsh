##! A bounded concurrent register experiment.
## A write with a numeric actor and positive operation counter.
export type Write = {actor: Int, counter: Int, value: Str, predecessors: List[Id]}

## Operation identity with a single-byte actor.
export type Id = {actor: Int, counter: Int}

## Concurrent writes retained by the register.
export type Document = {writes: List[Write]}

## One scalar string insertion into a root list, ordered after an optional
## element id (null inserts at the list head).
export type ListInsert = {actor: Int, counter: Int, after: Id?, value: Str}

## An update of one list element, or its deletion when `value` is null. It
## replaces the insertion and updates of that element named as predecessors.
export type ListEdit = {actor: Int, counter: Int, element: Id, value: Str?, predecessors: List[Id]}

## Insertions, updates and deletions retained by a list sequence.
export type ListDocument = {inserts: List[ListInsert], edits: List[ListEdit] = []}

## A value held by a list element, with the operation that wrote it.
export type ListValue = {actor: Int, counter: Int, value: Str}

## A visible list element. `id` is its insertion. `values` holds every value
## that no later operation replaced, in ascending operation order; the last is
## the one Automerge shows.
export type ListElement = {id: Id, values: List[ListValue]}

## The highest operation counter Automerge 3.6.0 accepts in a change.
export const MAX_COUNTER = 4294967294

const MAX_ENTRIES = 256
const MAX_VALUE_BYTES = 4096
const MAX_PREDECESSORS = 16

pure valid_id(actor: Int, counter: Int) -> Bool {
  actor >= 0 and actor <= 255 and counter > 0 and counter <= MAX_COUNTER
}

# Map a valid identity to an integer that sorts by counter, then actor.
pure rank(actor: Int, counter: Int) -> Int {
  counter * 256 + actor
}

## Create an empty register.
export pure empty() -> Document {
  {writes: []}
}

pure check_write(write: Write, known: Map[Int, Int]) -> Result[Unit, Error] {
  return Err(error.failure("invalid operation id")) unless valid_id(write.actor, write.counter)
  return Err(error.failure("write limit exceeded")) when write.value.byte_len() > MAX_VALUE_BYTES
  return Err(error.failure("write limit exceeded")) when write.predecessors.len() > MAX_PREDECESSORS
  var seen: Map[Int, Int] = {}
  for predecessor in write.predecessors {
    let {actor, counter} = predecessor
    return Err(error.failure("invalid predecessor")) unless valid_id(actor, counter)
    return Err(error.failure("invalid predecessor")) when counter >= write.counter
    let id = rank(actor, counter)
    return Err(error.failure("duplicate predecessor")) when id in seen
    return Err(error.failure("missing predecessor")) when id not in known
    seen[id] = 1
  }

  Ok(())
}

## Add writes in order. The given register is checked first, because a caller
## may have built it without `apply`: operation identities must be valid and
## unique, and every write must follow its predecessors.
export pure apply_all(doc: Document, writes: List[Write]) -> Result[Document, Error] {
  return Err(error.failure("document limit exceeded")) when doc.writes.len() > MAX_ENTRIES
  var known: Map[Int, Int] = {}
  for write in doc.writes {
    check_write(write, known)
    let id = rank(write.actor, write.counter)
    return Err(error.failure("duplicate operation id")) when id in known
    known[id] = known.len()
  }

  var next = doc.writes
  for write in writes {
    return Err(error.failure("invalid operation id")) unless valid_id(write.actor, write.counter)
    let id = rank(write.actor, write.counter)
    if let Ok(position) = known.get(id) {
      return Err(error.failure("duplicate operation id")) when next[position] != write
    } else {
      check_write(write, known)
      return Err(error.failure("document limit exceeded")) when next.len() >= MAX_ENTRIES
      known[id] = next.len()
      next += [write]
    }
  }

  Ok({writes: next})
}

## Add a write, rejecting conflicting operation identities.
export pure apply(doc: Document, write: Write) -> Result[Document, Error] {
  apply_all(doc, [write])
}

## Return writes not overwritten by another write.
export pure conflicts(doc: Document) -> List[Write] {
  var visible: List[Write] = []
  for write in doc.writes {
    var overwritten = false
    for other in doc.writes {
      for predecessor in other.predecessors {
        if predecessor.actor == write.actor and predecessor.counter == write.counter {
          overwritten = true
        }
      }
    }

    if ! overwritten {
      visible = visible + [write]
    }
  }

  visible
}

## Select the highest visible operation identifier.
export pure winner(doc: Document) -> Write? {
  var selected: Write? = null
  for write in conflicts(doc) {
    if selected == null {
      selected = write
    } else {
      let previous = selected?
      if write.counter > previous.counter {
        selected = write
      } else if write.counter == previous.counter and write.actor > previous.actor {
        selected = write
      }
    }
  }

  selected
}

## Create an empty list sequence.
export pure empty_list() -> ListDocument {
  {inserts: [], edits: []}
}

pure check_insert(insert: ListInsert, known: Map[Int, Int]) -> Result[Unit, Error] {
  return Err(error.failure("invalid list operation id")) unless valid_id(insert.actor, insert.counter)
  return Err(error.failure("list write limit exceeded")) when insert.value.byte_len() > MAX_VALUE_BYTES
  if let parent = insert.after {
    let {actor, counter} = parent
    return Err(error.failure("invalid list parent")) unless valid_id(actor, counter)
    return Err(error.failure("invalid list parent")) when counter >= insert.counter
    return Err(error.failure("missing list parent")) when rank(actor, counter) not in known
  }

  Ok(())
}

pure check_edit(
  edit: ListEdit,
  inserted: Map[Int, Int],
  edited: Map[Int, Int],
  edits: List[ListEdit],
) -> Result[Unit, Error] {
  return Err(error.failure("invalid list operation id")) unless valid_id(edit.actor, edit.counter)
  if let value = edit.value {
    return Err(error.failure("list write limit exceeded")) when value.byte_len() > MAX_VALUE_BYTES
  }

  let {actor, counter} = edit.element
  return Err(error.failure("invalid list element")) unless valid_id(actor, counter)
  let element = rank(actor, counter)
  return Err(error.failure("missing list element")) when element not in inserted
  # An editor changes an element it can see, so it replaces at least one value.
  return Err(error.failure("missing list predecessor")) when edit.predecessors.is_empty()
  return Err(error.failure("list write limit exceeded")) when edit.predecessors.len() > MAX_PREDECESSORS
  var seen: Map[Int, Int] = {}
  for predecessor in edit.predecessors {
    return Err(error.failure("invalid list predecessor")) unless valid_id(predecessor.actor, predecessor.counter)
    return Err(error.failure("invalid list predecessor")) when predecessor.counter >= edit.counter
    let id = rank(predecessor.actor, predecessor.counter)
    return Err(error.failure("duplicate list predecessor")) when id in seen
    seen[id] = 1
    continue when id == element
    if let Ok(position) = edited.get(id) {
      let earlier = edits[position]
      return Err(error.failure("invalid list predecessor")) when earlier.element != edit.element or earlier.value == null
    } else {
      return Err(error.failure("missing list predecessor"))
    }
  }

  Ok(())
}

## Add scalar string insertions in order, and then updates and deletions in
## order. The given list is checked first, because a caller may have built it
## without this module: identities must be valid and unique, every element must
## follow its parent, and every edit must follow the values it replaces.
export pure list_apply_all(
  doc: ListDocument,
  inserts: List[ListInsert],
  edits: List[ListEdit] = [],
) -> Result[ListDocument, Error] {
  return Err(error.failure("list limit exceeded")) when doc.inserts.len() > MAX_ENTRIES
  return Err(error.failure("list limit exceeded")) when doc.edits.len() > MAX_ENTRIES
  # Where each operation stands in the lists of insertions and of edits.
  var inserted: Map[Int, Int] = {}
  var edited: Map[Int, Int] = {}
  for insert in doc.inserts {
    check_insert(insert, inserted)
    let id = rank(insert.actor, insert.counter)
    return Err(error.failure("duplicate list operation id")) when id in inserted
    inserted[id] = inserted.len()
  }

  for edit in doc.edits {
    check_edit(edit, inserted, edited, doc.edits)
    let id = rank(edit.actor, edit.counter)
    return Err(error.failure("duplicate list operation id")) when id in inserted or id in edited
    edited[id] = edited.len()
  }

  var all_inserts = doc.inserts
  for insert in inserts {
    check_insert(insert, inserted)
    let id = rank(insert.actor, insert.counter)
    return Err(error.failure("duplicate list operation id")) when id in edited
    if let Ok(position) = inserted.get(id) {
      return Err(error.failure("duplicate list operation id")) when all_inserts[position] != insert
    } else {
      return Err(error.failure("list limit exceeded")) when all_inserts.len() >= MAX_ENTRIES
      inserted[id] = all_inserts.len()
      all_inserts += [insert]
    }
  }

  var all_edits = doc.edits
  for edit in edits {
    check_edit(edit, inserted, edited, all_edits)
    let id = rank(edit.actor, edit.counter)
    return Err(error.failure("duplicate list operation id")) when id in inserted
    if let Ok(position) = edited.get(id) {
      return Err(error.failure("duplicate list operation id")) when all_edits[position] != edit
    } else {
      return Err(error.failure("list limit exceeded")) when all_edits.len() >= MAX_ENTRIES
      edited[id] = all_edits.len()
      all_edits += [edit]
    }
  }

  Ok({inserts: all_inserts, edits: all_edits})
}

## Add one scalar string insertion, rejecting conflicting operation
## identities, invalid parent references and bounded-limit excess.
export pure list_apply(doc: ListDocument, insert: ListInsert) -> Result[ListDocument, Error] {
  list_apply_all(doc, [insert])
}

## Return all inserts, those of deleted elements included, in Automerge
## document order: siblings sharing one parent
## are ordered by descending operation id (counter, then actor), depth-first.
## Elements with an invalid or repeated identity, or without a valid parent,
## are left out; `list_apply_all` reports them.
export pure list_order(doc: ListDocument) -> List[ListInsert] {
  # Parents have smaller ids than their children. Taking elements in ascending
  # order meets every parent first and leaves the newest child at the head of
  # its sibling chain.
  let items = doc.inserts |> where valid_id(.actor, .counter) |> sort-by rank(.actor, .counter)
  let count = items.len()
  # Entry 0 stands for the list head and element i is entry i + 1.
  var parents = [0 for _ in range(count + 1)]
  var children = [0 for _ in range(count + 1)]
  var siblings = [0 for _ in range(count + 1)]
  var known: Map[Int, Int] = {}
  for i in range(count) {
    let item = items[i]
    let id = rank(item.actor, item.counter)
    continue when id in known
    var parent = 0
    if let after = item.after {
      continue unless valid_id(after.actor, after.counter)
      parent = known.get(rank(after.actor, after.counter)) ?? 0
      continue when parent == 0
    }

    let entry = i + 1
    known[id] = entry
    parents[entry] = parent
    siblings[entry] = children[parent]
    children[parent] = entry
  }

  var entry = children[0]
  let ordered: List[ListInsert] = collect {
    while entry != 0 {
      yield items[entry - 1]
      if children[entry] != 0 {
        entry = children[entry]
      } else {
        while entry != 0 and siblings[entry] == 0 {
          entry = parents[entry]
        }

        entry = siblings[entry]
      }
    }
  }
  ordered
}

## Return the visible elements in document order with their conflicting values.
export pure list_elements(doc: ListDocument) -> List[ListElement] {
  let edits = doc.edits |> where valid_id(.actor, .counter) |> sort-by rank(.actor, .counter)
  var replaced: Map[Int, Int] = {}
  var updates: Map[Int, List[ListValue]] = {}
  for edit in edits {
    let {actor, counter, element} = edit
    continue unless valid_id(element.actor, element.counter)
    for predecessor in edit.predecessors {
      replaced[rank(predecessor.actor, predecessor.counter)] = 1 when valid_id(predecessor.actor, predecessor.counter)
    }

    if let value = edit.value {
      let id = rank(element.actor, element.counter)
      updates[id] = [@updates.get(id) ?? [], ListValue(actor:, counter:, value:)]
    }
  }

  let elements: List[ListElement] = collect {
    for {actor, counter, value} in list_order(doc) {
      let id = rank(actor, counter)
      let written = [ListValue(actor:, counter:, value:), @updates.get(id) ?? []]
      let values = [item for item in written if rank(item.actor, item.counter) not in replaced]
      yield ListElement(Id(actor:, counter:), values) unless values.is_empty()
    }
  }
  elements
}

## Return visible list string values in deterministic document order.
export pure list_values(doc: ListDocument) -> List[Str] {
  [element.values[-1].value for element in list_elements(doc)]
}
