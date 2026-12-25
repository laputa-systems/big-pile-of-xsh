##! Two people edit one small plan while offline, exchange what the other one
##! lacks, and end with the same document. reference/replica_check.cjs makes the
##! same edits with Automerge 3.6.0 and compares every line printed here.
##! Usage: xsh demo/offline.xsh
use replica

const ANA = "a0000000000000000000000000000001"
const BEN = "b0000000000000000000000000000002"
const NOW = 1760000000

pure text(value: Str) -> replica.Action {
  .Set(.Text(value))
}

proc report(name: Str, state: replica.State) [error, io] {
  let shown = json.encode(replica.show(state))?
  print f"{name}: {shown}"
  print f"{name} heads: {replica.heads(state).join(" ")}"
}

proc main() [error, io] {
  let title: List[replica.Step] = [.Key("title")]
  let budget: List[replica.Step] = [.Key("budget")]
  let tasks: replica.Step = .Key("tasks")
  let name: replica.Step = .Key("name")
  let done: replica.Step = .Key("done")
  let start = replica.edit(
    replica.empty(),
    ANA,
    [
      .Put(title, text("Trip")),
      .Put(budget, .Set(.Counter(100))),
      .Put([tasks], .Make(.ListObject)),
      .Insert([tasks, .At(0)], [.Make(.MapObject)]),
      .Put([tasks, .At(0), name], .Make(.TextObject)),
      .Insert([tasks, .At(0), name, .At(0)], replica.letters("Book train")),
      .Put([tasks, .At(0), done], .Set(.Truth(false))),
    ],
    NOW,
  )?
  let shared = replica.deliver(replica.empty(), [start.change])?.state

  # Ana works on her copy.
  let ana = replica.edit(
    start.state,
    ANA,
    [
      .Put(title, text("Trip to Rome")),
      .Put(budget, .Increment(20)),
      .Insert([tasks, .At(0), name, .At(10)], replica.letters(" early")),
      .Put([tasks, .At(0), done], .Set(.Truth(true))),
    ],
    NOW,
  )?.state
  # Ben works on his, without seeing hers.
  let ben = replica.edit(
    shared,
    BEN,
    [
      .Put(title, text("Trip to Oslo")),
      .Put(budget, .Increment(-30)),
      .Insert([tasks, .At(0), name, .At(5)], replica.letters("the ")),
      .Insert([tasks, .At(1)], [.Make(.MapObject)]),
      .Put([tasks, .At(1), name], .Make(.TextObject)),
      .Insert([tasks, .At(1), name, .At(0)], replica.letters("Pack")),
    ],
    NOW,
  )?.state
  report("Ana offline", ana)
  report("Ben offline", ben)

  # Each sends what the other one's heads do not cover.
  let to_ben = replica.changes_since(ana, replica.heads(ben))
  let to_ana = replica.changes_since(ben, replica.heads(ana))
  let ana_both = replica.deliver(ana, to_ana)?.state
  let ben_both = replica.deliver(ben, to_ben)?.state
  assert replica.objects(ana_both) == replica.objects(ben_both)
  assert replica.heads(ana_both) == replica.heads(ben_both)
  report("Both", ana_both)
  for {id, action} in replica.conflicts(ana_both, title)? {
    if let .Set(.Text(value)) = action {
      print f"title by {id}: {value}"
    }
  }

  # Ben settles the title, and Ana gets that change.
  let settled = replica.edit(ben_both, BEN, [.Put(title, text("Rome, then Oslo"))], NOW)?
  let last = replica.deliver(ana_both, [settled.change])?.state
  assert replica.objects(last) == replica.objects(settled.state)
  report("Settled", last)

  # Both keep the plan as a file.
  let kept = replica.load(replica.save(last)?)?
  assert replica.objects(kept) == replica.objects(last) and replica.heads(kept) == replica.heads(last)
}
