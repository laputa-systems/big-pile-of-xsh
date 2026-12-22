// The edits of demo/offline.xsh made with Automerge, for its fixtures and for
// the comparison of its output. The caller fixes the clock.
const A = require("@automerge/automerge");

const ANA = "a0000000000000000000000000000001";
const BEN = "b0000000000000000000000000000002";
const scalar = value => new A.ImmutableString(value);

function plan() {
  const start = A.change(A.init(ANA), doc => {
    doc.title = scalar("Trip");
    doc.budget = new A.Counter(100);
    doc.tasks = [];
    doc.tasks.push({});
    doc.tasks[0].name = "Book train";
    doc.tasks[0].done = false;
  });
  const ana = A.change(A.clone(start, ANA), doc => {
    doc.title = scalar("Trip to Rome");
    doc.budget.increment(20);
    A.splice(doc, ["tasks", 0, "name"], 10, 0, " early");
    doc.tasks[0].done = true;
  });
  const ben = A.change(A.clone(start, BEN), doc => {
    doc.title = scalar("Trip to Oslo");
    doc.budget.increment(-30);
    A.splice(doc, ["tasks", 0, "name"], 5, 0, "the ");
    doc.tasks.push({});
    doc.tasks[1].name = "Pack";
  });
  const both = A.merge(A.clone(ana, ANA), ben);
  const settled = A.change(A.clone(both, BEN), doc => {
    doc.title = scalar("Rome, then Oslo");
  });
  return { start, ana, ben, both, settled };
}

module.exports = { plan };
