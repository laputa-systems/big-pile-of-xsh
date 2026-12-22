const assert = require("node:assert/strict");
const A = require("@automerge/automerge");

for (const reversed of [false, true]) {
  const a = A.from({ x: "first" }, "01");
  const b = A.from({ x: "second" }, "02");
  const merged = reversed ? A.merge(b, a) : A.merge(a, b);
  assert.equal(merged.x, "second");
  assert.deepEqual(A.getConflicts(merged, "x"), { "1@01": "first", "1@02": "second" });
}
const initial = A.from({ x: "first" }, "01");
const next = A.change(A.clone(initial, "02"), doc => { doc.x = "new"; });
assert.equal(next.x, "new");
assert.equal(A.getConflicts(next, "x"), undefined);

// Multi-actor cases use immutable scalar strings so each write is one
// operation and explicit counters align with the native register model.
const scalar = value => new A.ImmutableString(value);
const visible = doc => String(doc.x);

function branchDocs() {
  const a = A.from({ x: scalar("first") }, "01");
  const b = A.from({ x: scalar("second") }, "02");
  return {
    left: A.change(A.clone(a, "01"), doc => { doc.x = scalar("left"); }),
    right: A.change(A.clone(b, "02"), doc => { doc.x = scalar("right"); }),
  };
}

// Causal branch overwrites converge in both merge orders.
for (const reversed of [false, true]) {
  const { left, right } = branchDocs();
  const merged = reversed ? A.merge(right, left) : A.merge(left, right);
  assert.equal(visible(merged), "right");
  assert.deepEqual(A.getConflicts(merged, "x"), { "2@01": "left", "2@02": "right" });
}

// Merging both branches through actor 03 resolves the conflict.
{
  const { left, right } = branchDocs();
  const merged = A.merge(left, right);
  const resolved = A.change(A.clone(merged, "03"), doc => { doc.x = scalar("resolved"); });
  assert.equal(visible(resolved), "resolved");
  assert.equal(A.getConflicts(resolved, "x"), undefined);
}

// Overwriting one branch keeps the concurrent branch visible.
{
  const a = A.from({ x: scalar("first") }, "01");
  const b = A.from({ x: scalar("second") }, "02");
  const left = A.change(A.clone(a, "01"), doc => { doc.x = scalar("left"); });
  const merged = A.merge(left, b);
  assert.equal(visible(merged), "left");
  assert.deepEqual(A.getConflicts(merged, "x"), { "2@01": "left", "1@02": "second" });
}

// Three concurrent actors: actor 03 wins the equal-counter tie-break.
{
  const a = A.from({ x: scalar("a") }, "01");
  const b = A.from({ x: scalar("b") }, "02");
  const c = A.from({ x: scalar("c") }, "03");
  const merged = A.merge(A.merge(a, b), c);
  assert.equal(visible(merged), "c");
  assert.deepEqual(A.getConflicts(merged, "x"), { "1@01": "a", "1@02": "b", "1@03": "c" });
  const resolved = A.change(A.clone(merged, "04"), doc => { doc.x = scalar("all"); });
  assert.equal(visible(resolved), "all");
  assert.equal(A.getConflicts(resolved, "x"), undefined);
}

// A higher counter wins even when the actor is lower.
{
  const base = A.from({ x: scalar("old") }, "01");
  const high = A.change(A.clone(base, "01"), doc => { doc.x = scalar("new"); });
  const low = A.from({ x: scalar("low") }, "02");
  const merged = A.merge(high, low);
  assert.equal(visible(merged), "new");
  assert.deepEqual(A.getConflicts(merged, "x"), { "2@01": "new", "1@02": "low" });
}

// Replaying a duplicate branch change does not change conflicts or heads.
{
  const { left, right } = branchDocs();
  const duplicate = A.clone(left);
  const merged = A.merge(left, right);
  const replayed = A.merge(merged, duplicate);
  assert.equal(visible(replayed), "right");
  assert.deepEqual(A.getConflicts(replayed, "x"), { "2@01": "left", "2@02": "right" });
  assert.deepEqual(A.getHeads(replayed), A.getHeads(merged));
}

// Invalid causal histories are rejected only by the native apply boundary;
// Automerge's public API constructs valid changes, so no oracle case exists.

// Root list creation and concurrent scalar string insertions converge in both
// merge orders with deterministic sibling order by descending operation id.
function listPair() {
  const base = A.from({ items: [] }, "05");
  const left = A.change(A.clone(base, "05"), doc => {
    doc.items.insertAt(0, scalar("a1"));
    doc.items.insertAt(0, scalar("a2"));
  });
  const right = A.change(A.clone(base, "06"), doc => {
    doc.items.insertAt(0, scalar("b1"));
  });
  return { left, right };
}

for (const reversed of [false, true]) {
  const { left, right } = listPair();
  const merged = reversed ? A.merge(right, left) : A.merge(left, right);
  assert.deepEqual(merged.items.map(String), ["a2", "b1", "a1"]);
}

{
  const { left, right } = listPair();
  const merged = A.merge(left, right);
  const replayed = A.merge(A.clone(merged), A.clone(left));
  assert.deepEqual(replayed.items.map(String), ["a2", "b1", "a1"]);
  assert.deepEqual(A.getHeads(replayed), A.getHeads(merged));
}

// An update keeps an element that a concurrent change deleted, and a deleted
// element keeps its place for what was inserted after it.
{
  const shared = A.from({ items: [scalar("a"), scalar("b")] }, "01");
  const update = A.change(A.clone(shared, "02"), doc => {
    doc.items[0] = scalar("A");
  });
  const deletion = A.change(A.clone(shared, "03"), doc => {
    doc.items.deleteAt(0, 2);
  });
  const tail = A.change(A.clone(shared, "04"), doc => {
    doc.items.insertAt(1, scalar("x"));
  });
  assert.deepEqual(A.merge(A.clone(deletion), update).items.map(String), ["A"]);
  assert.deepEqual(A.merge(A.clone(update), deletion).items.map(String), ["A"]);
  assert.deepEqual(A.merge(A.clone(deletion), tail).items.map(String), ["x"]);
}

console.log("Both merge orders, causal overwrite, multi-actor conflicts, list edits and replay matched");
