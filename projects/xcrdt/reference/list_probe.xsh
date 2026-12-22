##! Replay list editing scenarios with the XSH library for reference/list_check.cjs.
##! Usage: xsh reference/list_probe.xsh SCENARIOS.json
##! A scenario has replicas, changes made elsewhere and steps. A step makes a
##! change on one replica or delivers changes to it by number. One JSON line
##! per step reports the new change, if any, and what the replica then holds.

use change
use document

type Action = {kind: Str, index: Int, count: Int, values: List[Str]}

type Step = {
  kind: Str,
  replica: Int,
  key: Str,
  actions: List[Action],
  time: Int,
  changes: List[Int],
}

type Scenario = {actors: List[Int], given: List[Str], steps: List[Step]}

type View = {
  change: Str,
  pending: Int,
  heads: List[Str],
  lists: Map[List[List[document.ListValue]]],
  registers: Map[List[document.ListValue]],
}

pure view(state: change.State, made: Str, pending: Int) -> View {
  let lists: Map[List[List[document.ListValue]]] = {
    key: [element.values for element in document.list_elements(doc)]
    for {key, value: doc} in state.lists
  }
  let registers: Map[List[document.ListValue]] = {
    key: [
      document.ListValue(actor: write.actor, counter: write.counter, value: write.value)
      for write in document.conflicts(doc) |> sort-by .counter * 256 + .actor
    ]
    for {key, value: doc} in state.registers
  }
  {change: made, pending: pending, heads: change.heads(state), lists: lists, registers: registers}
}

pure edit(state: change.State, actor: Int, step: Step) -> Result[change.LocalChange, Error] {
  match step.kind {
    "create" => change.create_list(state, actor, step.key, step.time)
    "edit" => {
      let actions: List[change.ListAction] = collect {
        for action in step.actions {
          match action.kind {
            "insert" => yield .Insert(action.index, action.values)
            "update" => yield .Update(action.index, action.values[0])
            "delete" => yield .Delete(action.index, action.count)
            else => return Err(error.failure(f"unknown action {action.kind}"))
          }
        }
      }
      change.edit_list(state, actor, step.key, actions, step.time)
    }
    else => Err(error.failure(f"unknown step {step.kind}"))
  }
}

proc replay(scenario: Scenario) {
  var states = [change.empty() for _ in scenario.actors]
  var held: List[List[Bytes]] = [[] for _ in scenario.actors]
  var made = [text.base64_decode()? for text in scenario.given]
  for step in scenario.steps {
    let replica = step.replica
    if step.kind == "offer" {
      # Changes that the replica may refuse. It stays as it was either way.
      let offered = change.import_unordered(states[replica], [made[i] for i in step.changes])
      if let Ok(delivery) = offered {
        let answer = if delivery.pending.is_empty() { "accepted" } else { "refused" }
        print (json.encode(view(delivery.state, answer, delivery.pending.len()))?)
      } else {
        print (json.encode(view(states[replica], "refused", 0))?)
      }
    } else if step.kind == "deliver" {
      let arriving = [@held[replica], @[made[i] for i in step.changes]]
      let delivery = change.import_unordered(states[replica], arriving)?
      states[replica] = delivery.state
      held[replica] = delivery.pending
      print (json.encode(view(delivery.state, "", delivery.pending.len()))?)
    } else {
      let local = edit(states[replica], scenario.actors[replica], step)?
      let _ = change.validate(local.state)?
      states[replica] = local.state
      made += [local.change]
      print (json.encode(view(local.state, local.change.hex(), held[replica].len()))?)
    }
  }
}

cli main(file: Path) {
  for scenario in json.read(file)?.require(List[Scenario])? {
    replay(scenario)
  }
}
