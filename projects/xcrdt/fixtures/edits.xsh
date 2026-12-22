##! Edit a list of maps COUNT times and print what is left, to measure the
##! cost of an edit. MODE is `one` for a single change, `many` for one change
##! per edit, or `deliver`, which also delivers those changes to a second
##! replica in one call, last one first.
use replica

const ACTORS = ["0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a", "0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"]

# Three insertions of a value and one update or deletion, at scattered places.
pure step(i: Int, length: Int) -> replica.Edit {
  let list: replica.Step = .Key("items")
  if i % 8 == 7 {
    .Put([list, .At(i * 5 % length)], .Delete)
  } else if i % 8 == 3 {
    .Put([list, .At(i * 3 % length)], .Set(.Whole(i)))
  } else {
    .Insert([list, .At(i * 7919 % (length + 1))], [.Set(.Text(f"item {i}"))])
  }
}

cli main(mode: Str, count: Int) [error] {
  var length = 0
  let edits: List[replica.Edit] = collect {
    for i in range(count) {
      yield step(i, length)
      if i % 8 == 7 {
        length -= 1
      } else if i % 8 != 3 {
        length += 1
      }
    }
  }
  let start = replica.edit(replica.empty(), ACTORS[0], [.Put([.Key("items")], .Make(.ListObject))], 0)?
  var state = start.state
  var chunks = [start.change]
  if mode == "one" {
    if count > 0 {
      let made = replica.edit(state, ACTORS[0], edits, 0)?
      state = made.state
    }
  } else {
    for i in range(count) {
      let made = replica.edit(state, ACTORS[i % 2], [edits[i]], i)?
      state = made.state
      chunks += [made.change]
    }
  }

  if mode == "deliver" {
    let {state: other, pending} = replica.deliver(
      replica.empty(),
      [
        chunks[chunks.len() - 1 - i]
        for i in range(chunks.len())
      ],
    )?
    assert pending.is_empty()
    assert replica.objects(other) == replica.objects(state)
  }

  print bytes.from_text(json.encode(replica.show(state))?).sha256().hex()
}
