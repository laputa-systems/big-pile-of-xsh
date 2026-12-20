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

## Create an empty register.
export pure empty() -> Document {
  {writes: []}
}

## Add a write, rejecting conflicting operation identities.
export pure apply(doc: Document, write: Write) -> Result[Document, Error] {
  if write.actor < 0 or write.actor > 255 or write.counter <= 0 {
    return Err(error.failure("invalid operation id"))
  }

  if write.value.byte_len() > 4096 or write.predecessors.len() > 16 {
    return Err(error.failure("write limit exceeded"))
  }

  for existing in doc.writes {
    if existing.actor == write.actor and existing.counter == write.counter {
      return Ok(doc) when existing == write
      return Err(error.failure("duplicate operation id"))
    }
  }

  return Err(error.failure("document limit exceeded")) when doc.writes.len() >= 256
  var seen: List[Id] = []
  for predecessor in write.predecessors {
    if predecessor.actor < 0 or predecessor.actor > 255 {
      return Err(error.failure("invalid predecessor"))
    }

    if predecessor.counter <= 0 or predecessor.counter >= write.counter {
      return Err(error.failure("invalid predecessor"))
    }

    return Err(error.failure("duplicate predecessor")) when predecessor in seen
    var found = false
    for existing in doc.writes {
      if existing.actor == predecessor.actor and existing.counter == predecessor.counter {
        found = true
      }
    }

    return Err(error.failure("missing predecessor")) unless found
    seen = seen + [predecessor]
  }

  Ok({writes: doc.writes + [write]})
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

## Add one scalar string insertion, rejecting conflicting operation
## identities, invalid parent references and bounded-limit excess.
export pure list_apply(doc: ListDocument, insert: ListInsert) -> Result[ListDocument, Error] {
  if insert.actor < 0 or insert.actor > 255 or insert.counter <= 0 {
    return Err(error.failure("invalid list operation id"))
  }

  if insert.value.byte_len() > 4096 {
    return Err(error.failure("list write limit exceeded"))
  }

  if insert.after != null {
    let anchor = insert.after
    if anchor.actor < 0 or anchor.actor > 255 or anchor.counter <= 0 {
      return Err(error.failure("invalid list parent"))
    }

    return Err(error.failure("invalid list parent")) when anchor.counter >= insert.counter
    var found = false
    for existing in doc.inserts {
      if existing.actor == anchor.actor and existing.counter == anchor.counter {
        found = true
      }
    }

    return Err(error.failure("missing list parent")) unless found
  }

  for existing in doc.inserts {
    if existing.actor == insert.actor and existing.counter == insert.counter {
      return Ok(doc) when existing == insert
      return Err(error.failure("duplicate list operation id"))
    }
  }

  return Err(error.failure("list limit exceeded")) when doc.inserts.len() >= 256
  Ok({inserts: doc.inserts + [insert]})
}

pure list_precedes(a: ListInsert, b: ListInsert) -> Bool {
  return true when a.counter > b.counter
  return true when a.counter == b.counter and a.actor > b.actor
  false
}

pure insert_descending(items: List[ListInsert], item: ListInsert) -> List[ListInsert] {
  var placed = false
  let out: List[ListInsert] = collect {
    for existing in items {
      if ! placed and list_precedes(item, existing) {
        yield item
        placed = true
      }

      yield existing
    }

    yield item unless placed
  }
  out
}

pure list_children(doc: ListDocument, parent: Id?) -> List[ListInsert] {
  var out: List[ListInsert] = []
  for item in doc.inserts {
    if parent == null {
      if item.after == null {
        out = insert_descending(out, item)
      }
    } else {
      let wanted = parent
      if item.after != null {
        let after = item.after
        if after.actor == wanted.actor and after.counter == wanted.counter {
          out = insert_descending(out, item)
        }
      }
    }
  }

  out
}

## Return inserts in Automerge document order: siblings sharing one parent
## are ordered by descending operation id (counter, then actor), depth-first.
export pure list_order(doc: ListDocument) -> List[ListInsert] {
  var stack = list_children(doc, null)
  let ordered: List[ListInsert] = collect {
    while ! stack.is_empty() {
      let item = stack[0]
      yield item
      let children = list_children(doc, Id(actor: item.actor, counter: item.counter))
      stack = children + stack[1..]
    }
  }
  ordered
}

## Return visible list string values in deterministic document order.
export pure list_values(doc: ListDocument) -> List[Str] {
  [item.value for item in list_order(doc)]
}
