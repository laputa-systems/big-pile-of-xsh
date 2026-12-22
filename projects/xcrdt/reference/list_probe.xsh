##! Replay list editing scenarios with the XSH library for reference/list_check.cjs.
##! Usage: xsh reference/list_probe.xsh SCENARIOS.json
##! A scenario has replicas, changes made elsewhere and steps. A step makes a
##! change on one replica or delivers changes to it by number. One JSON line
##! per step reports the new change, if any, and what the replica then holds.

use change
use document

type Step = {
  kind: Str,
  replica: Int,
  key: Str,
  index: Int,
  values: List[Str],
  time: Int,
  changes: List[Int],
}

type Scenario = {actors: List[Int], given: List[Str], steps: List[Step]}

type Entry = {counter: Int, actor: Int, value: Str}

type View = {change: Str, pending: Int, heads: List[Str], lists: Map[List[List[Entry]]]}

pure view(state: change.State, made: Str, pending: Int) -> View {
  let lists: Map[List[List[Entry]]] = {
    key: [[Entry(counter: item.counter, actor: item.actor, value: item.value)] for item in document.list_order(doc)]
    for {key, value: doc} in state.lists
  }
  {change: made, pending: pending, heads: change.heads(state), lists: lists}
}

pure edit(state: change.State, actor: Int, step: Step) -> Result[change.LocalChange, Error] {
  match step.kind {
    "create" => change.create_list(state, actor, step.key, step.time)
    "insert" => change.insert_at(state, actor, step.key, step.index, step.values, step.time)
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
      # One change that the replica may refuse, leaving it as it was.
      let offered = change.import_changes(states[replica], [made[i] for i in step.changes])
      print (json.encode(view(states[replica], if offered is Ok(_) { "accepted" } else { "refused" }, 0))?)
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
