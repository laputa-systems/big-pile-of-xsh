// Compare list changes made by XSH with the locked @automerge/automerge
// release, both ways, on seeded random editing histories. Set NODE_PATH as
// described in PARITY.md and run from projects/xcrdt:
//   node reference/list_check.cjs [SCENARIOS] [SEED]
const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const A = require("@automerge/automerge");
const packagePath = path.resolve(path.dirname(require.resolve("@automerge/automerge")), "../..", "package.json");
assert.equal(JSON.parse(fs.readFileSync(packagePath, "utf8")).version, "3.6.0");

const root = path.resolve(__dirname, "..");
const count = Number(process.argv[2] ?? 40);
let random = Number(process.argv[3] ?? 20261222) >>> 0;
let now = 0;
Date.now = () => now * 1000;

// mulberry32
function next() {
  random = (random + 0x6d2b79f5) >>> 0;
  let t = random;
  t = Math.imul(t ^ (t >>> 15), t | 1);
  t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
  return (t ^ (t >>> 14)) >>> 0;
}
const below = n => next() % n;
const pick = items => items[below(items.length)];
function shuffle(items) {
  const out = [...items];
  for (let i = out.length - 1; i > 0; i--) {
    const j = below(i + 1);
    [out[i], out[j]] = [out[j], out[i]];
  }
  return out;
}

const scalar = value => new A.ImmutableString(value);
const hexActor = actor => actor.toString(16).padStart(2, "0");
const hex = bytes => Buffer.from(bytes).toString("hex");
const TEXTS = ["", "", "a", "a", "b", "é", "日本", "😀", "x".repeat(40), "y".repeat(300)];
const TIMES = [0, 1, -1, 1760000000, -62135596800, 2 ** 33, 63, 64, -64, -65];

// The document as the XSH probe reports it: sorted heads, and every root list
// with each element's conflict set as (counter, actor, value).
function view(doc, change = "") {
  const backend = A.getBackend(doc);
  const lists = {};
  for (const key of Object.keys(doc)) {
    const object = A.getObjectId(doc[key]);
    lists[key] = [...doc[key]].map((visible, index) => {
      const entries = backend.getAll(object, index).map(([type, value, id]) => {
        assert.equal(type, "str");
        const [counter, actor] = id.split("@");
        return { counter: Number(counter), actor: parseInt(actor, 16), value };
      });
      entries.sort((a, b) => a.counter - b.counter || a.actor - b.actor);
      assert.equal(String(visible), entries.at(-1).value);
      return entries;
    });
  }
  return { change, heads: [...A.getHeads(doc)].sort(), lists };
}

function randomScenario() {
  const actors = shuffle([...Array(256).keys()]).slice(0, 2 + below(3));
  const docs = actors.map(actor => A.init(hexActor(actor)));
  const steps = [];
  const expected = [];
  const changes = [];
  const seen = actors.map(() => new Set());
  const step = fields => ({ key: "", index: 0, values: [], time: 0, changes: [], ...fields });
  const pendingOf = replica => {
    // A change is applied once all it depends on is, so count what is held.
    const applied = new Set(A.getAllChanges(docs[replica]).map(change => A.decodeChange(change).hash));
    return [...seen[replica]].filter(i => !applied.has(changes[i].hash)).length;
  };
  const edit = (fields, action) => {
    const { replica } = fields;
    now = pick(TIMES);
    docs[replica] = A.change(docs[replica], action);
    const bytes = A.getLastLocalChange(docs[replica]);
    changes.push({ bytes: Buffer.from(bytes), hash: A.decodeChange(bytes).hash });
    seen[replica].add(changes.length - 1);
    steps.push(step({ ...fields, time: now }));
    expected.push({ ...view(docs[replica], hex(bytes)), pending: pendingOf(replica) });
  };
  const deliver = (replica, order) => {
    [docs[replica]] = A.applyChanges(docs[replica], order.map(i => changes[i].bytes));
    for (const i of order) seen[replica].add(i);
    steps.push(step({ kind: "deliver", replica, changes: order }));
    expected.push({ ...view(docs[replica]), pending: pendingOf(replica) });
  };

  const keys = ["items", "clé"].slice(0, 1 + below(2));
  for (const key of keys) {
    edit({ kind: "create", replica: 0, key }, doc => {
      doc[key] = [];
    });
  }
  const all = () => [...changes.keys()];
  for (let replica = 1; replica < actors.length; replica++) deliver(replica, shuffle(all()));
  const rounds = 12 + below(24);
  for (let round = 0; round < rounds; round++) {
    const replica = below(actors.length);
    if (below(3) === 0) {
      // Some of the changes, in any order, some of them again.
      const some = shuffle(all()).slice(0, 1 + below(changes.length));
      deliver(replica, shuffle([...some, ...some.slice(0, below(3))]));
      continue;
    }
    const key = pick(keys);
    const length = docs[replica][key].length;
    const index = pick([0, length, below(length + 1)]);
    const values = Array.from({ length: 1 + below(5) }, () => pick(TEXTS));
    edit({ kind: "insert", replica, key, index, values }, doc => {
      doc[key].insertAt(index, ...values.map(scalar));
    });
  }
  for (const replica of actors.keys()) {
    deliver(replica, shuffle([...all(), ...all().slice(0, below(4))]));
    assert.deepEqual(expected.at(-1).lists, expected.at(-replica - 1).lists);
    assert.equal(expected.at(-1).pending, 0);
  }
  return { scenario: { actors, given: [], steps }, expected, changes, doc: docs[0] };
}

function runXsh(scenarios) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "xcrdt-list-"));
  const file = path.join(dir, "scenarios.json");
  fs.writeFileSync(file, JSON.stringify(scenarios));
  const result = spawnSync("xsh", ["reference/list_probe.xsh", file], {
    cwd: root,
    encoding: "utf8",
    maxBuffer: 1 << 30,
    env: { ...process.env, XSH_MODULE_PATH: "", XSH_PREPARED_CACHE: "off" },
  });
  fs.rmSync(dir, { recursive: true });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, `XSH replay failed: ${result.stderr}`);
  return result.stdout.trimEnd().split("\n").map(line => JSON.parse(line));
}

const runs = Array.from({ length: count }, randomScenario);
const totals = { made: 0, delivered: 0, held: 0, heads: 0, conflicts: 0 };

// XSH makes the same edits. Every change has to match Automerge's byte for
// byte, and every replica has to hold the same state, heads and conflicts
// after every step.
const views = runXsh(runs.map(run => run.scenario));
let at = 0;
for (const [number, run] of runs.entries()) {
  const made = [];
  for (const [index, wanted] of run.expected.entries()) {
    const actual = views[at++];
    assert.deepEqual(actual, wanted, `scenario ${number}, step ${index}: ${JSON.stringify(run.scenario.steps[index])}`);
    if (actual.change) {
      made.push(Buffer.from(actual.change, "hex"));
      totals.made += 1;
    } else {
      totals.delivered += run.scenario.steps[index].changes.length;
    }
    if (actual.pending) totals.held += 1;
    if (actual.heads.length > 1) totals.heads += 1;
    if (Object.values(actual.lists).flat().some(entries => entries.length > 1)) totals.conflicts += 1;
  }
  // Automerge loads the bytes XSH made, in shuffled order with repeats.
  const wanted = view(run.doc);
  const again = made.slice(0, below(made.length + 1));
  let loaded = A.init();
  for (const change of shuffle([...made, ...again])) loaded = A.loadIncremental(loaded, change);
  assert.deepEqual(view(loaded), wanted, `scenario ${number}: loadIncremental`);
  const [applied] = A.applyChanges(A.init(), shuffle([...made, ...again]));
  assert.deepEqual(view(applied), wanted, `scenario ${number}: applyChanges`);
}
assert.equal(at, views.length);

// XSH imports the changes Automerge made, one at a time in shuffled order
// with repeats.
const imports = runs.map(run => {
  const order = run.changes.map((_, index) => index);
  const steps = shuffle([...order, ...order.slice(0, below(5))]).map(index => ({
    kind: "deliver", replica: 0, key: "", index: 0, values: [], time: 0, changes: [index],
  }));
  return { actors: [0], given: run.changes.map(change => change.bytes.toString("base64")), steps };
});
const imported = runXsh(imports);
at = 0;
for (const [number, run] of runs.entries()) {
  at += imports[number].steps.length;
  assert.deepEqual(imported[at - 1], { ...view(run.doc), pending: 0 }, `scenario ${number}: import`);
}
assert.equal(at, imported.length);
// Changes no editor makes, built with Automerge's own encoder on one shared
// base. Each row says whether Automerge takes the change and then shows
// the result and lists its changes, whether it can then save and reload the document, and whether XSH
// takes the change. XSH is stricter: it refuses every history Automerge
// cannot reload, and references the dependencies do not cover. The one
// exception is a counter near the limit, where Automerge runs out of memory.
now = 0;
const base = A.change(A.from({ items: [] }, "05"), doc => {
  doc.items.push(scalar("a"), scalar("b"), scalar("c"));
});
const [createBytes, pushBytes] = A.getAllChanges(base);
const createHash = A.decodeChange(createBytes).hash;
const pushHash = A.decodeChange(pushBytes).hash;
const insertion = op => ({ action: "set", obj: "1@05", elemId: "4@05", insert: true, value: "v", pred: [], ...op });
const crafted = (change, op = {}) =>
  A.encodeChange({
    actor: "06", seq: 1, startOp: 5, time: 0, message: null, deps: [pushHash], ops: [insertion(op)], ...change,
  });
const offers = [
  ["control", crafted({}), true, true, true],
  ["repeated operation id", crafted({ actor: "05", seq: 3, startOp: 4 }, { elemId: "2@05" }), false, false, false],
  ["counter behind its history", crafted({ startOp: 2 }, { elemId: "_head" }), true, false, false],
  ["own history not named", crafted({ actor: "05", seq: 3, deps: [createHash] }), true, false, false],
  ["parent outside its history", crafted({ deps: [createHash] }, { elemId: "3@05" }), true, true, false],
  ["repeated dependency", crafted({ deps: [pushHash, pushHash] }), true, true, false],
  ["counter at the limit", crafted({ startOp: 2 ** 32 - 2 }), true, false, true],
  ["counter past the limit", crafted({ startOp: 2 ** 32 - 1 }), false, false, false],
  ["missing parent", crafted({}, { elemId: "9@05" }), false, false, false],
  ["parent made by the same operation", crafted({}, { elemId: "5@06" }), false, false, false],
  ["missing list", crafted({}, { obj: "9@05", elemId: "_head" }), false, false, false],
  ["insertion with a predecessor", crafted({}, { pred: ["3@05"] }), false, false, false],
  ["first change numbered 3", crafted({ seq: 3 }), false, false, false],
  ["skipped sequence", crafted({ actor: "05", seq: 4 }), false, false, false],
  ["forked sequence", crafted({ actor: "05", seq: 2, deps: [createHash] }), false, false, false],
];
const offered = runXsh([
  {
    actors: [0],
    given: [createBytes, pushBytes, ...offers.map(([, bytes]) => bytes)].map(b => Buffer.from(b).toString("base64")),
    steps: [[0, 1], ...offers.map((_, i) => [i + 2])].map((changes, i) => ({
      kind: i ? "offer" : "deliver", replica: 0, key: "", index: 0, values: [], time: 0, changes,
    })),
  },
]);
function attempt(action) {
  try {
    action();
    return true;
  } catch {
    return false;
  }
}
for (const [i, [name, bytes, taken, reloads, xsh]] of offers.entries()) {
  const offer = () => {
    const [doc] = A.applyChanges(A.applyChanges(A.init(), [createBytes, pushBytes])[0], [bytes]);
    A.getAllChanges(doc);
    return doc;
  };
  assert.equal(attempt(() => view(offer())), taken, `Automerge taking: ${name}`);
  assert.equal(attempt(() => view(A.load(A.save(offer())))), reloads, `Automerge reloading: ${name}`);
  assert.equal(offered[i + 1].change === "accepted", xsh, `XSH taking: ${name}`);
}

// The random histories have to reach the interesting cases.
assert.ok(totals.held > 0 && totals.heads > 0);

console.log(
  `${count} random list histories matched Automerge 3.6.0: ${totals.made} changes byte for byte, ` +
    `${views.length} states (${totals.heads} with several heads, ${totals.conflicts} with element conflicts, ` +
    `${totals.held} with changes held back), ${totals.delivered} deliveries, both imports ` +
    `and ${offers.length} crafted changes`,
);
