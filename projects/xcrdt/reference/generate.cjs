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
