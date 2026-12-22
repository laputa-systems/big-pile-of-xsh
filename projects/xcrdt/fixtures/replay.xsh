##! Three replicas take turns making COUNT edits of one list. A fourth receives every
##! change backwards and shows what it holds.
use change

cli main(count: Int) [error] {
  let created = change.create_list(change.empty(), 1, "items", 0)?
  var state = created.state
  var changes = [created.change]
  var length = 0
  for i in range(count) {
    let action: change.ListAction = if i % 8 == 7 {
      .Delete(i * 5 % length, 1)
    } else if i % 8 == 5 {
      .Update(i * 3 % length, f"changed {i}")
    } else {
      .Insert(i * 7 % (length + 1), [f"item {i}"])
    }
    let made = change.edit_list(state, i % 3 + 1, "items", [action], i + 1)?
    length = change.list_values(made.state, "items").len()
    state = made.state
    changes += [made.change]
  }

  let backwards = [changes[changes.len() - 1 - i] for i in range(changes.len())]
  let delivery = change.import_unordered(change.empty(), backwards)?
  assert delivery.pending.is_empty()
  assert change.heads(delivery.state) == change.heads(state)
  for value in change.list_values(delivery.state, "items") { print $value }
}
