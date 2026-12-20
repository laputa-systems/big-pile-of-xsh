##! A bounded concurrent register experiment.
## A write with a numeric actor and positive operation counter.
export type Write = {actor: Int, counter: Int, value: Str, predecessors: List[Id]}

## Operation identity with a single-byte actor.
export type Id = {actor: Int, counter: Int}

## Concurrent writes retained by the register.
export type Document = {writes: List[Write]}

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
