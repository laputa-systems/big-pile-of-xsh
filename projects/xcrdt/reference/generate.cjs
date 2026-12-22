// Generate and verify native-test change fixtures from the locked
// @automerge/automerge release. Set NODE_PATH to the disposable
// node_modules directory from PARITY.md and run from projects/xcrdt:
//   node reference/generate.cjs --write
//   node reference/generate.cjs
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

// Fix the wall clock so getChanges timestamps (and therefore change bytes,
// checksums and dependency hashes) are deterministic across regenerations.
Date.now = () => 1760000000000;

const A = require("@automerge/automerge");
const { plan } = require("./plan.cjs");
const packagePath = path.resolve(path.dirname(require.resolve("@automerge/automerge")), "../..", "package.json");
assert.equal(JSON.parse(fs.readFileSync(packagePath, "utf8")).version, "3.6.0");

const scalar = value => new A.ImmutableString(value);
const changes = doc => A.getAllChanges(doc).map(change => Buffer.from(change));

const aDoc = A.from({ x: scalar("first") }, "01");
const bDoc = A.from({ x: scalar("second") }, "02");
const aChanges = changes(aDoc);
const bChanges = changes(bDoc);
const leftDoc = A.change(A.clone(aDoc, "01"), doc => {
  doc.x = scalar("left");
});
const leftChanges = changes(leftDoc);
const rightDoc = A.change(A.clone(bDoc, "02"), doc => {
  doc.x = scalar("right");
});
const rightChanges = changes(rightDoc);
const merged = A.merge(leftDoc, rightDoc);
assert.equal(String(merged.x), "right");
assert.deepEqual(A.getConflicts(merged, "x"), { "2@01": "left", "2@02": "right" });
const resolvedDoc = A.change(A.clone(merged, "03"), doc => {
  doc.x = scalar("resolved");
});
assert.equal(String(resolvedDoc.x), "resolved");
assert.equal(A.getConflicts(resolvedDoc, "x"), undefined);
const resolvedChanges = changes(resolvedDoc);
const multiDoc = A.change(A.clone(aDoc, "01"), doc => {
  doc.x = scalar("b");
  doc.x = scalar("c");
});
const multiChanges = changes(multiDoc);
const blankDoc = A.from({ x: scalar("") }, "01");
const textDoc = A.from({ x: "plain text" }, "01");
const blankChanges = changes(blankDoc);
const textChanges = changes(textDoc);

// Root list creation followed by concurrent scalar string insertions at the
// list head. Actor 05 inserts two items in one change (counters 2 and 3) and
// actor 06 inserts one concurrent item (counter 2) so sibling order exercises
// both the counter and actor tie-breaks. Actor 07 then inserts after an
// existing item from actor 05 to cover non-head element keys and non-author
// actor table entries.
function listPair() {
  const base = A.from({ items: [] }, "05");
  const left = A.change(A.clone(base, "05"), doc => {
    doc.items.insertAt(0, scalar("a1"));
    doc.items.insertAt(0, scalar("a2"));
  });
  const right = A.change(A.clone(base, "06"), doc => {
    doc.items.insertAt(0, scalar("b1"));
  });
  return { base, left, right };
}

const listPairDocs = listPair();
const listBaseChanges = changes(listPairDocs.base);
const listLeftChanges = changes(listPairDocs.left);
const listRightChanges = changes(listPairDocs.right);
const listMerged = A.merge(A.clone(listPairDocs.left), A.clone(listPairDocs.right));
const listMergedReversed = A.merge(A.clone(listPairDocs.right), A.clone(listPairDocs.left));
for (const merged of [listMerged, listMergedReversed]) {
  assert.deepEqual(merged.items.map(String), ["a2", "b1", "a1"]);
}
const listReplay = A.merge(A.clone(listMerged), A.clone(listPairDocs.left));
assert.deepEqual(listReplay.items.map(String), ["a2", "b1", "a1"]);
assert.deepEqual(A.getHeads(listReplay), A.getHeads(listMerged));
const listAfterDoc = A.change(A.clone(listMerged, "07"), doc => {
  doc.items.insertAt(1, scalar("tail"));
});
assert.deepEqual(listAfterDoc.items.map(String), ["a2", "tail", "b1", "a1"]);
const listAfterReversed = A.merge(A.clone(listMergedReversed), A.clone(listAfterDoc));
assert.deepEqual(listAfterReversed.items.map(String), ["a2", "tail", "b1", "a1"]);
const listAfterChanges = changes(listAfterDoc);
assert.equal(listBaseChanges.length, 1);
assert.equal(listLeftChanges.length, 2);
assert.equal(listRightChanges.length, 2);
assert.equal(listAfterChanges.length, 4);
assert.deepEqual(listLeftChanges[0], listBaseChanges[0]);
assert.deepEqual(listRightChanges[0], listBaseChanges[0]);
const listAfterByActor = new Map(listAfterChanges.map(change => [A.decodeChange(change).actor, change]));
for (const actor of ["05", "06", "07"]) {
  assert.ok(listAfterByActor.has(actor));
}

// Actors 08 and 09 change the merged list at once. Both update its second
// element, and 09 also deletes the first. Actor 01 then mixes an update of the
// conflicted element, insertions with an empty string and a deletion.
const listUpdateDoc = A.change(A.clone(listMerged, "08"), doc => {
  doc.items[1] = scalar("b8");
});
const listDeleteDoc = A.change(A.clone(listMerged, "09"), doc => {
  doc.items[1] = scalar("b9");
  doc.items.deleteAt(0);
});
const listConflict = A.merge(A.clone(listUpdateDoc), A.clone(listDeleteDoc));
assert.deepEqual(listConflict.items.map(String), ["b9", "a1"]);
assert.deepEqual(A.getConflicts(listConflict.items, 0), { "4@08": "b8", "4@09": "b9" });
const listMixedDoc = A.change(A.clone(listConflict, "01"), doc => {
  doc.items[0] = scalar("both");
  doc.items.insertAt(1, scalar(""), scalar("new"));
  doc.items.deleteAt(3);
});
assert.deepEqual(listMixedDoc.items.map(String), ["both", "", "new"]);
assert.equal(A.getConflicts(listMixedDoc.items, 0), undefined);
const lastBy = doc => Buffer.from(A.getLastLocalChange(doc));

// Four concurrent root changes: two writers conflict on x and two on y.
const xLeftDoc = A.from({ x: scalar("x-left") }, "01");
const xRightDoc = A.from({ x: scalar("x-right") }, "02");
const yLeftDoc = A.from({ y: scalar("y-left") }, "03");
const yRightDoc = A.from({ y: scalar("y-right") }, "04");
const concurrent = A.merge(A.merge(xLeftDoc, xRightDoc), A.merge(yLeftDoc, yRightDoc));
assert.equal(String(concurrent.x), "x-right");
assert.equal(String(concurrent.y), "y-right");
assert.deepEqual(A.getConflicts(concurrent, "x"), { "1@01": "x-left", "1@02": "x-right" });
assert.deepEqual(A.getConflicts(concurrent, "y"), { "1@03": "y-left", "1@04": "y-right" });
const concurrentChanges = changes(concurrent);
assert.equal(concurrentChanges.length, 4);
const concurrentByActor = new Map(concurrentChanges.map(change => [A.decodeChange(change).actor, change]));
for (const actor of ["01", "02", "03", "04"]) {
  assert.ok(concurrentByActor.has(actor));
}
assert.equal(A.decodeChange(blankChanges[0]).actor, A.decodeChange(aChanges[0]).actor);
assert.equal(A.decodeChange(blankChanges[0]).seq, 1);
assert.notDeepEqual(blankChanges[0], aChanges[0]);

assert.equal(aChanges.length, 1);
assert.equal(bChanges.length, 1);
assert.equal(leftChanges.length, 2);
assert.equal(rightChanges.length, 2);
assert.equal(resolvedChanges.length, 5);
assert.equal(multiChanges.length, 2);
assert.equal(blankChanges.length, 1);
assert.equal(textChanges.length, 1);
assert.deepEqual(leftChanges[0], aChanges[0]);
assert.deepEqual(rightChanges[0], bChanges[0]);

// Whole documents: the plan of demo/offline.xsh, and one change with every kind
// of value and object, whose nested objects Automerge numbers in its own order.
const last = doc => Buffer.from(A.getLastLocalChange(doc));
const { start, ana, ben, settled } = plan();
const everything = A.change(A.init("c0000000000000000000000000000003"), { message: "every kind" }, doc => {
  doc.scalars = [];
  // Each replaces a string, since the library inserts some numbers as other types.
  for (const [i, value] of [null, true, false, -5, new A.Uint(300), 1.5, Infinity, scalar("é"), new Uint8Array([0, 255]), new Date(-1500), new A.Counter(7)].entries()) {
    doc.scalars.push(scalar(""));
    doc.scalars[i] = value;
  }
  doc.nested = { list: [[1, [2]], { deep: { deeper: scalar("v") } }], empty: {} };
  doc.text = "hé😀";
});

const fixtures = {
  "single_first.bin": aChanges[0],
  "single_second.bin": bChanges[0],
  "branch_left.bin": leftChanges[1],
  "branch_right.bin": rightChanges[1],
  "resolved.bin": resolvedChanges[4],
  "multi.bin": multiChanges[1],
  "blank.bin": blankChanges[0],
  "text.bin": textChanges[0],
  "concurrent_x_left.bin": concurrentByActor.get("01"),
  "concurrent_x_right.bin": concurrentByActor.get("02"),
  "concurrent_y_left.bin": concurrentByActor.get("03"),
  "concurrent_y_right.bin": concurrentByActor.get("04"),
  "list_create.bin": listBaseChanges[0],
  "list_left.bin": listLeftChanges[1],
  "list_right.bin": listRightChanges[1],
  "list_after.bin": listAfterByActor.get("07"),
  "list_update.bin": lastBy(listUpdateDoc),
  "list_delete.bin": lastBy(listDeleteDoc),
  "list_mixed.bin": lastBy(listMixedDoc),
  "plan_start.bin": last(start),
  "plan_ana.bin": last(ana),
  "plan_ben.bin": last(ben),
  "plan_settled.bin": last(settled),
  "everything.bin": last(everything),
};

const fixtureDir = path.join(__dirname, "..", "fixtures", "changes");
const write = process.argv.includes("--write");
fs.mkdirSync(fixtureDir, { recursive: true });
let totalBytes = 0;
for (const [name, bytes] of Object.entries(fixtures)) {
  totalBytes += bytes.length;
  const target = path.join(fixtureDir, name);
  if (write) {
    fs.writeFileSync(target, bytes);
  } else {
    assert.deepEqual(fs.readFileSync(target), bytes, `fixture ${name} differs; run with --write`);
  }
}

console.log(
  `Automerge 3.6.0 ${write ? "wrote" : "verified"} ${Object.keys(fixtures).length} getChanges fixtures (${totalBytes} bytes)`,
);
