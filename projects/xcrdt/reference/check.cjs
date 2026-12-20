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
console.log("Both merge orders and causal overwrite matched");
