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

## Concurrent scalar string inserts retained by a list sequence.
export type ListDocument = {inserts: List[ListInsert]}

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
  {inserts: []}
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

## Add scalar string insertions in order. The given list is checked first,
## because a caller may have built it without `list_apply`: element identities
## must be valid and unique, and every element must follow its parent.
export pure list_apply_all(doc: ListDocument, inserts: List[ListInsert]) -> Result[ListDocument, Error] {
  return Err(error.failure("list limit exceeded")) when doc.inserts.len() > MAX_ENTRIES
  var known: Map[Int, Int] = {}
  for insert in doc.inserts {
    check_insert(insert, known)
    let id = rank(insert.actor, insert.counter)
    return Err(error.failure("duplicate list operation id")) when id in known
    known[id] = known.len()
  }

  var next = doc.inserts
  for insert in inserts {
    check_insert(insert, known)
    let id = rank(insert.actor, insert.counter)
    if let Ok(position) = known.get(id) {
      return Err(error.failure("duplicate list operation id")) when next[position] != insert
    } else {
      return Err(error.failure("list limit exceeded")) when next.len() >= MAX_ENTRIES
      known[id] = next.len()
      next += [insert]
    }
  }

  Ok({inserts: next})
}

## Add one scalar string insertion, rejecting conflicting operation
## identities, invalid parent references and bounded-limit excess.
export pure list_apply(doc: ListDocument, insert: ListInsert) -> Result[ListDocument, Error] {
  list_apply_all(doc, [insert])
}

## Return inserts in Automerge document order: siblings sharing one parent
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

## Return visible list string values in deterministic document order.
export pure list_values(doc: ListDocument) -> List[Str] {
  [item.value for item in list_order(doc)]
}
