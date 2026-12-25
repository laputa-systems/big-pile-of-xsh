##! Replay editing scenarios on whole documents for reference/replica_check.cjs.
##! Usage: xsh reference/replica_probe.xsh SCENARIOS.json
##! A scenario has replicas, changes made elsewhere and steps. A step makes a
##! change on one replica, delivers changes to it by number, or offers changes
##! that it may refuse, or writes it to a file or reads it from one. One JSON line
##! per step reports what the replica holds.

use replica

type Content = {type: Str, text: Str}

type Place = {key: Str?, at: Int}

type Edit = {insert: Bool, path: List[Place], contents: List[Content]}

type Step = {
  kind: Str,
  replica: Int,
  edits: List[Edit],
  time: Int,
  changes: List[Int],
}

type Scenario = {actors: List[Str], given: List[Str], steps: List[Step]}

type Shown = {id: Str, type: Str, text: Str}

type Object = {type: Str, fields: Map[List[Shown]], elements: List[List[Shown]]}

type View = {change: Str, pending: Int, heads: List[Str], objects: Map[Object]}

pure kind_name(kind: replica.Kind) -> Str {
  match kind {
    replica.MapObject => "map"
    replica.ListObject => "list"
    replica.TextObject => "text"
  }
}

# Numbers and bytes as text, so that nothing is lost in JSON.
pure content(held: replica.Action) -> Result[Content, Error] {
  match held {
    replica.Make(kind) => Ok({type: kind_name(kind), text: ""})
    replica.Delete => Ok({type: "del", text: ""})
    replica.Increment(amount) => Ok({type: "inc", text: f"{amount}"})
    replica.Set(value) => {
      match value {
        replica.Text(text) => Ok({type: "str", text: text})
        replica.Whole(number) => Ok({type: "int", text: f"{number}"})
        replica.Unsigned(number) => Ok({type: "uint", text: f"{number}"})
        replica.Counter(number) => Ok({type: "counter", text: f"{number}"})
        replica.Time(number) => Ok({type: "timestamp", text: f"{number}"})
        replica.Truth(flag) => Ok({type: "boolean", text: f"{flag}"})
        replica.Blob(data) => Ok({type: "bytes", text: data.hex()})
        replica.Real(number) => Ok({type: "f64", text: bytes.pack_float(number, "binary64", "big")?.hex()})
        replica.Nothing => Ok({type: "null", text: ""})
      }
    }
  }
}

pure unhex(text: Str) -> Result[Bytes, Error] {
  bytes.from_ints([f"0x{text.byte_slice(i * 2, 2)}" as Int for i in range(text.byte_len() / 2)])
}

pure action(item: Content) -> Result[replica.Action, Error] {
  let {type: name, text} = item
  match name {
    "map" => Ok(.Make(.MapObject))
    "list" => Ok(.Make(.ListObject))
    "text" => Ok(.Make(.TextObject))
    "del" => Ok(.Delete)
    "inc" => Ok(.Increment(text as Int))
    "str" => Ok(.Set(.Text(text)))
    "int" => Ok(.Set(.Whole(text as Int)))
    "uint" => Ok(.Set(.Unsigned(text as Int)))
    "counter" => Ok(.Set(.Counter(text as Int)))
    "timestamp" => Ok(.Set(.Time(text as Int)))
    "boolean" => Ok(.Set(.Truth(text == "true")))
    "bytes" => Ok(.Set(.Blob(unhex(text)?)))
    "f64" => Ok(.Set(.Real(bytes.unpack_float(unhex(text)?, 0, "binary64", "big")?)))
    "null" => Ok(.Set(.Nothing))
    else => Err(error.failure(f"unknown content {name}"))
  }
}

pure shown(entries: List[replica.Entry]) -> Result[List[Shown], Error] {
  let out: List[Shown] = collect {
    for {id, action: held} in entries {
      let {type: name, text} = content(held)?
      yield Shown(id:, type: name, text:)
    }
  }
  Ok(out)
}

pure view(state: replica.State, made: Str, pending: Int) -> Result[View, Error] {
  let objects: Map[Object] = {
    key: Object(
      kind_name(held.kind),
      {
        name: shown(entries)?
        for {key: name, value: entries} in held.fields
      },
      [
        shown(entries)?
        for entries in held.elements
      ],
    )
    for {key, value: held} in replica.objects(state)
  }
  Ok({change: made, pending: pending, heads: replica.heads(state), objects: objects})
}

pure edits(step: Step) -> Result[List[replica.Edit], Error] {
  let out: List[replica.Edit] = collect {
    for edit in step.edits {
      let path: List[replica.Step] = [
        if let key = place.key { .Key(key) } else { .At(place.at) }
        for place in edit.path
      ]
      let actions = [action(item)? for item in edit.contents]
      if edit.insert {
        yield .Insert(path, actions)
      } else {
        yield .Put(path, actions[0])
      }
    }
  }
  Ok(out)
}

proc replay(scenario: Scenario) {
  var states = [replica.empty() for _ in scenario.actors]
  var held: List[List[Bytes]] = [[] for _ in scenario.actors]
  var made = [text.base64_decode()? for text in scenario.given]
  for step in scenario.steps {
    let at = step.replica
    if step.kind == "offer" {
      # Changes that the replica may refuse. It stays as it was either way.
      let offered = replica.deliver(states[at], [made[i] for i in step.changes])
      if let Ok({state, pending}) = offered {
        let answer = if pending.is_empty() { "accepted" } else { "refused" }
        print (json.encode(view(state, answer, pending.len())?)?)
      } else {
        print (json.encode(View("refused", 0, [], {}))?)
      }
    } else if step.kind == "deliver" {
      for i in step.changes {
        assert replica.encode(replica.decode(made[i])?)? == made[i], f"change {i} written again"
      }

      let {state, pending} = replica.deliver(states[at], [@held[at], @[made[i] for i in step.changes]])?
      states[at] = state
      held[at] = pending
      print (json.encode(view(state, "", pending.len())?)?)
    } else if step.kind == "save" {
      # The replica goes on from what it reads back.
      let data = replica.save(states[at])?
      states[at] = replica.load(data)?
      print (json.encode(view(states[at], data.hex(), held[at].len())?)?)
    } else if step.kind == "load" {
      states[at] = replica.load(made[step.changes[0]])?
      print (json.encode(view(states[at], "", 0)?)?)
    } else if step.kind == "check" {
      let _ = replica.validate(states[at])?
      print (json.encode(replica.show(states[at]))?)
    } else {
      let local = replica.edit(states[at], scenario.actors[at], edits(step)?, step.time)?
      states[at] = local.state
      made += [local.change]
      print (json.encode(view(local.state, local.change.hex(), held[at].len())?)?)
    }
  }
}

cli main(file: Path) {
  for scenario in json.read(file)?.require(List[Scenario])? {
    replay(scenario)
  }
}
