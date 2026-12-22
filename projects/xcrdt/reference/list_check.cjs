// Compare list changes made by XSH with the locked @automerge/automerge
// release, both ways, on seeded random editing histories, and what both sides
// make of crafted and damaged list and register changes. Set NODE_PATH as
// described in PARITY.md and run from projects/xcrdt:
//   node reference/list_check.cjs [SCENARIOS] [SEED]
const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const { createHash } = require("node:crypto");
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

// The document as the XSH probe reports it: sorted heads, and the conflict set
// of every root register and list element as (counter, actor, value).
function view(doc, change = "") {
  const backend = A.getBackend(doc);
  const lists = {};
  const registers = {};
  const conflicts = (object, at, visible) => {
    const entries = backend.getAll(object, at).map(([type, value, id]) => {
      assert.equal(type, "str");
      const [counter, actor] = id.split("@");
      return { counter: Number(counter), actor: parseInt(actor, 16), value };
    });
    entries.sort((a, b) => a.counter - b.counter || a.actor - b.actor);
    assert.equal(String(visible), entries.at(-1).value);
    return entries;
  };
  for (const key of Object.keys(doc)) {
    if (Array.isArray(doc[key])) {
      const object = A.getObjectId(doc[key]);
      lists[key] = [...doc[key]].map((visible, index) => conflicts(object, index, visible));
    } else {
      registers[key] = conflicts("_root", key, doc[key]);
    }
  }
  return { change, heads: [...A.getHeads(doc)].sort(), lists, registers };
}

function randomScenario() {
  const actors = shuffle([...Array(256).keys()]).slice(0, 2 + below(3));
  const docs = actors.map(actor => A.init(hexActor(actor)));
  const steps = [];
  const expected = [];
  const changes = [];
  const seen = actors.map(() => new Set());
  const step = fields => ({ key: "", actions: [], time: 0, changes: [], ...fields });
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
  // Half of the histories keep to short lists, where replicas often change the
  // same element at once.
  const narrow = below(2) === 1;
  const near = length => below(narrow ? Math.min(2, length) : length);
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
    // One change of one to four insertions, updates and deletions. The list
    // is followed as plain strings to know its length and which updates
    // Automerge drops because they change nothing.
    const actions = [];
    const now = [...docs[replica][key]].map((value, i) => (A.getConflicts(docs[replica][key], i) ? null : String(value)));
    let changed = false;
    for (let rest = 1 + below(4); rest > 0 || !changed; rest--) {
      const kind = now.length ? pick(["insert", narrow ? "update" : "insert", "update", "update", "delete"]) : "insert";
      if (kind === "insert") {
        const index = pick([0, now.length, below(now.length + 1)]);
        const values = Array.from({ length: 1 + below(narrow ? 1 : 5) }, () => pick(TEXTS));
        actions.push({ kind, index, count: 0, values });
        now.splice(index, 0, ...values);
        changed = true;
      } else if (kind === "update") {
        const index = near(now.length);
        const value = pick(TEXTS);
        actions.push({ kind, index, count: 0, values: [value] });
        if (now[index] !== value) changed = true;
        else totals.unchanged += 1;
        now[index] = value;
      } else {
        const index = near(now.length);
        const count = 1 + below(Math.min(3, now.length - index));
        actions.push({ kind, index, count, values: [] });
        now.splice(index, count);
        changed = true;
      }
    }
    edit({ kind: "edit", replica, key, actions }, doc => {
      for (const { kind, index, count, values } of actions) {
        if (kind === "insert") doc[key].insertAt(index, ...values.map(scalar));
        else if (kind === "update") doc[key][index] = scalar(values[0]);
        else doc[key].deleteAt(index, count);
      }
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

const totals = { made: 0, delivered: 0, held: 0, heads: 0, conflicts: 0, unchanged: 0 };
const runs = Array.from({ length: count }, randomScenario);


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
    kind: "deliver", replica: 0, key: "", actions: [], time: 0, changes: [index],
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
// the result and lists its changes, whether it can then save and reload the
// document, and whether XSH takes the change. XSH is stricter: in these tables
// it refuses what Automerge cannot reload, and references the dependencies do
// not cover. The one exception is a counter near the limit, where Automerge
// runs out of memory.
now = 0;
const base = A.change(A.from({ items: [] }, "05"), doc => {
  doc.items.push(scalar("a"), scalar("b"), scalar("c"));
});
const [createBytes, pushBytes] = A.getAllChanges(base);
const creationHash = A.decodeChange(createBytes).hash;
const pushHash = A.decodeChange(pushBytes).hash;
const insertion = op => ({ action: "set", obj: "1@05", elemId: "4@05", insert: true, value: "v", pred: [], ...op });
const crafted = (change, op = {}) =>
  A.encodeChange({
    actor: "06", seq: 1, startOp: 5, time: 0, message: null, deps: [pushHash], ops: [insertion(op)], ...change,
  });
const update = { elemId: "3@05", insert: false, pred: ["3@05"] };
const deletion = { ...update, action: "del", value: undefined };
const offers = [
  ["control", crafted({}), true, true, true],
  ["repeated operation id", crafted({ actor: "05", seq: 3, startOp: 4 }, { elemId: "2@05" }), false, false, false],
  ["counter behind its history", crafted({ startOp: 2 }, { elemId: "_head" }), true, false, false],
  ["own history not named", crafted({ actor: "05", seq: 3, deps: [creationHash] }), true, false, false],
  ["parent outside its history", crafted({ deps: [creationHash] }, { elemId: "3@05" }), true, true, false],
  ["repeated dependency", crafted({ deps: [pushHash, pushHash] }), true, true, false],
  ["counter at the limit", crafted({ startOp: 2 ** 32 - 2 }), true, false, true],
  ["counter past the limit", crafted({ startOp: 2 ** 32 - 1 }), false, false, false],
  ["missing parent", crafted({}, { elemId: "9@05" }), false, false, false],
  ["parent made by the same operation", crafted({}, { elemId: "5@06" }), false, false, false],
  ["update", crafted({}, update), true, true, true],
  ["update with an unknown predecessor", crafted({}, { ...update, pred: ["9@05"] }), true, false, false],
  ["update without a predecessor", crafted({}, { ...update, pred: [] }), true, true, false],
  ["update replacing another element", crafted({}, { ...update, pred: ["2@05"] }), false, false, false],
  ["update of a missing element", crafted({}, { ...update, elemId: "9@05", pred: ["3@05"] }), true, false, false],
  ["deletion", crafted({}, deletion), true, true, true],
  ["deletion without a predecessor", crafted({}, { ...deletion, pred: [] }), false, false, false],
  ["missing list", crafted({}, { obj: "9@05", elemId: "_head" }), false, false, false],
  ["insertion with a predecessor", crafted({}, { pred: ["3@05"] }), false, false, false],
  ["first change numbered 3", crafted({ seq: 3 }), false, false, false],
  ["skipped sequence", crafted({ actor: "05", seq: 4 }), false, false, false],
  ["forked sequence", crafted({ actor: "05", seq: 2, deps: [creationHash] }), false, false, false],
];
const offered = runXsh([
  {
    actors: [0],
    given: [createBytes, pushBytes, ...offers.map(([, bytes]) => bytes)].map(b => Buffer.from(b).toString("base64")),
    steps: [[0, 1], ...offers.map((_, i) => [i + 2])].map((changes, i) => ({
      kind: i ? "offer" : "deliver", replica: 0, key: "", actions: [], time: 0, changes,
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

const fixture = name => fs.readFileSync(path.join(root, "fixtures", "changes", `${name}.bin`));

// Take a change apart into the bytes before its columns, the other actors apart
// from those, and its columns; and put it together with the right lengths and
// checksum.
function takeApart(chunk) {
  let at = 9;
  const number = () => {
    let value = 0;
    for (let place = 1; ; place *= 128) {
      assert.ok(at < chunk.length);
      const byte = chunk[at++];
      value += (byte & 127) * place;
      if (byte < 128) return value;
    }
  };
  const run = length => [...chunk.subarray(at, (at += length))];
  number();
  const start = at;
  run(32 * number());
  run(number());
  for (let field = 0; field < 3; field++) number(); // sequence, first counter, time
  run(number());
  const head = [...chunk.subarray(start, at)];
  const others = Array.from({ length: number() }, () => run(number()));
  const columns = Array.from({ length: number() }, () => [number(), number()]).map(([spec, length]) => [spec, run(length)]);
  assert.equal(at, chunk.length);
  return { head, others, columns };
}
function number(value) {
  return value < 128 ? [value] : [(value % 128) + 128, ...number(Math.floor(value / 128))];
}
function sign(chunk) {
  createHash("sha256").update(chunk.subarray(8)).digest().copy(chunk, 4, 0, 4);
  return chunk;
}
function putTogether({ head, others, columns }) {
  const body = [
    ...head,
    ...number(others.length), ...others.flatMap(actor => [...number(actor.length), ...actor]),
    ...number(columns.length), ...columns.flatMap(([spec, data]) => [...number(spec), ...number(data.length)]),
    ...columns.flatMap(([, data]) => data),
  ];
  return sign(Buffer.from([133, 111, 74, 131, 0, 0, 0, 0, 1, ...number(body.length), ...body]));
}
for (const file of fs.readdirSync(path.join(root, "fixtures", "changes"))) {
  const chunk = fixture(path.basename(file, ".bin"));
  assert.deepEqual(putTogether(takeApart(chunk)), chunk);
}

// Register changes and other spellings of a change's columns. Each row gives a
// whole history in dependency order, and then the same answers as above. XSH
// has to give its answer for every order in which the changes can arrive.
// Automerge does not: it panics when a predecessor its change does not depend
// on arrives later.
const write = (actor, startOp, deps, ops = [{}], seq = 1) =>
  Buffer.from(A.encodeChange({
    actor, seq, startOp, time: 0, message: null, deps: deps.map(b => A.decodeChange(b).hash).sort(),
    ops: ops.map(op => ({ action: "set", obj: "_root", key: "x", value: actor, pred: [], ...op })),
  }));
const w1 = write("01", 1, []);
const w2 = write("02", 1, []);
const otherKey = write("04", 1, [], [{ key: "y" }]);
const late = write("02", 2, [otherKey]);
const w1b = write("01", 2, [w1], [{ pred: ["1@01"] }], 2);
const w1c = write("01", 3, [w1b], [{ pred: ["2@01"] }, { pred: ["3@01"] }], 3);
const replacing = (startOp, deps, ...pred) => write("03", startOp, deps, [{ pred }]);
const respelled = (name, edit) => {
  const parts = takeApart(fixture(name));
  const columns = new Map(parts.columns);
  edit(columns, parts);
  return putTogether({ ...parts, columns: [...columns].sort(([a], [b]) => a - b) });
};
const single = edit => [respelled("single_first", edit)];
const lists = ["list_create", "list_left", "list_right"].map(fixture);
const listed = edit => [...lists, respelled("list_after", edit)];
const pushed = edit => [lists[0], respelled("list_left", edit)];
const branches = ["single_first", "single_second", "branch_left", "branch_right"].map(fixture);
const merged = edit => [...branches, respelled("resolved", edit)];
const histories = [
  ["replacing write", [w1, replacing(2, [w1], "1@01")], true, true, true],
  ["write without a predecessor", [w1, replacing(2, [w1])], true, true, true],
  ["two writes with one predecessor", [w1, write("03", 2, [w1], [{ pred: ["1@01"] }, { pred: ["1@01"] }])], true, true, true],
  ["predecessor of an earlier change", [w1, w1b, w1c, replacing(5, [w1c], "1@01")], true, true, true],
  ["predecessor outside its history", [w1, w2, replacing(2, [w1], "1@02")], true, true, false],
  ["predecessor held back by its own dependency", [w1, otherKey, late, replacing(3, [w1], "2@02")], true, true, false],
  ["one of two predecessors outside its history", [w1, w2, replacing(2, [w1], "1@01", "1@02")], true, true, false],
  ["predecessor in a later change of a known actor", [w1, w1b, w1c, replacing(5, [w1b], "3@01")], true, true, false],
  ["unknown predecessor", [w1, replacing(2, [w1], "1@02")], false, false, false],
  ["predecessor of another key", [w1, otherKey, replacing(2, [w1, otherKey], "1@04")], false, false, false],
  ["predecessor made by the same operation", [w1, replacing(2, [w1], "2@03")], false, false, false],
  ["repeated predecessor", [w1, replacing(2, [w1], "1@01", "1@01")], true, true, false],
  ["same columns", single(() => {}), true, true, true],
  ["single value as a run of one", single(c => c.set(112, [1, 0])), true, false, false],
  ["single key as a run of one", single(c => c.set(21, [1, 1, 120])), true, false, false],
  ["null run of none", single(c => c.set(112, [127, 0, 0, 0])), true, false, false],
  ["run in two parts", pushed(c => c.set(66, [127, 1, 127, 1])), true, false, false],
  ["run as single values", pushed(c => c.set(66, [126, 1, 1])), true, false, false],
  ["insert flags with an empty run", single(c => c.set(52, [1, 0])), true, false, false],
  ["empty object columns", single(c => c.set(1, []).set(2, [])), true, false, false],
  ["object columns of nulls", single(c => c.set(1, [0, 1]).set(2, [0, 1])), true, false, false],
  ["empty element column", single(c => c.set(17, [])), true, false, false],
  ["empty key column", listed(c => c.set(21, [])), true, false, false],
  ["key column of nulls", listed(c => c.set(21, [0, 1])), true, false, false],
  ["empty predecessor actors", single(c => c.set(113, [])), false, false, false],
  ["empty predecessor counters", single(c => c.set(115, [])), false, false, false],
  ["empty predecessor columns", single(c => c.set(113, []).set(115, [])), true, false, false],
  ["mark expansion of false", single(c => c.set(148, [1])), true, false, false],
  ["mark names of null", listed(c => c.set(165, [0, 1])), true, false, false],
  ["predecessors in another order", merged(c => c.set(113, [126, 2, 1])), true, false, false],
  ["actors in another order", merged((c, parts) => parts.others.reverse() && c.set(113, [126, 2, 1])), true, false, false],
  ["repeated actor", merged((_, parts) => parts.others.push([2])), true, false, false],
  ["author among the other actors", merged((_, parts) => parts.others.push([3])), true, false, false],
  ["unused actor", merged((_, parts) => parts.others.push([9])), false, false, false],
];
function orders(items) {
  if (items.length < 2) return [items];
  return items.flatMap((item, i) => orders(items.toSpliced(i, 1)).map(rest => [item, ...rest]));
}
const arrivals = histories.flatMap(([name, changes, , , xsh]) => orders(changes).map(order => ({ name, changes, order, xsh })));
const given = [...new Set(arrivals.flatMap(({ changes }) => changes))];
const answers = runXsh([
  {
    actors: [0],
    given: given.map(b => b.toString("base64")),
    steps: arrivals.map(({ order }) => ({
      kind: "offer", replica: 0, key: "", actions: [], time: 0, changes: order.map(b => given.indexOf(b)),
    })),
  },
]);
for (const [name, changes, taken, reloads] of histories) {
  const offer = () => {
    const [doc] = A.applyChanges(A.init(), changes);
    // Automerge keeps quiet about a change it holds back.
    assert.equal(A.getAllChanges(doc).length, changes.length);
    return doc;
  };
  assert.equal(attempt(() => view(offer())), taken, `Automerge taking: ${name}`);
  assert.equal(attempt(() => assert.deepEqual(view(A.load(A.save(offer()))), view(offer()))), reloads, `Automerge reloading: ${name}`);
}
for (const [i, { name, changes, xsh }] of arrivals.entries()) {
  assert.equal(answers[i].change === "accepted", xsh, `XSH taking: ${name}`);
  if (xsh) assert.deepEqual(answers[i], { ...view(A.applyChanges(A.init(), changes)[0], "accepted"), pending: 0 }, name);
}

// Damaged changes with the checksum made right again. In the first group one to
// three bytes are replaced. In the others bytes of the columns are inserted,
// deleted or replaced, runs are spelled another way or the other actors change,
// one to three times, and the lengths are made right too. Whatever XSH takes, Automerge has to take, show
// and reload with the same result. XSH may refuse more.
const listHistory = ["list_create", "list_left", "list_right", "list_update", "list_delete"].map(fixture);
const listSources = ["list_mixed", "list_mixed", "list_after"].map(fixture);
function replaceBytes(source) {
  const chunk = Buffer.from(source);
  // The magic, checksum, type and length take the first 11 bytes at most, and
  // the dependencies follow. Leave those alone: they would only go missing.
  const start = 11 + 1 + 32 * chunk[chunk[9] & 128 ? 11 : 10];
  for (let edits = 1 + below(3); edits > 0; edits--) {
    const at = start + below(chunk.length - start);
    chunk[at] = pick([0, 1, 2, 3, 127, 128, 255, chunk[at] ^ (1 << below(8)), (chunk[at] + 1) & 255]);
  }
  return sign(chunk);
}
function editColumns(source) {
  const parts = takeApart(source);
  const byte = () => pick([0, 0, 1, 2, 3, 4, 125, 126, 127, 128, below(256)]);
  for (let edits = 1 + below(3); edits > 0; edits--) {
    if (below(12) === 0) {
      if (below(2)) parts.others.reverse();
      else parts.others.splice(below(parts.others.length + 1), below(2), [below(10)]);
      continue;
    }
    const spec = pick([1, 2, 17, 19, 21, 52, 66, 86, 87, 112, 113, 115, 148, 165]);
    if (below(5) === 0 && !parts.columns.some(([known]) => known === spec)) {
      parts.columns.push([spec, pick([[], [byte()], [0, byte()], [byte(), byte()]])]);
      parts.columns.sort(([a], [b]) => a - b);
      continue;
    }
    const [, data] = pick(parts.columns);
    const at = below(data.length + 1);
    const kind = below(5);
    if (kind === 0) data.splice(at, 0, byte());
    else if (kind === 1) data.splice(at, 1);
    else if (kind === 2) data.splice(at, 1, byte());
    else if (kind === 3) data.splice(at, 0, ...pick([[0, 0], [0, 1], [1, byte()], [127, byte()]]));
    // One value as a run, or a run of the same value split in two.
    else if (data[at] === 127) data[at] = 1;
    else if (data[at] > 1 && data[at] < 64) data.splice(at, 1, data[at] - 1, data[at + 1] ?? 0, 1);
  }
  return putTogether(parts);
}
const groups = [
  ["replaced bytes", 1500, listHistory, listSources, replaceBytes],
  ["list columns", 1500, listHistory, listSources, editColumns],
  ["register columns", 1500, branches, ["resolved", "resolved", "multi"].map(fixture), editColumns],
];
const damage = groups.map(([name, size, history, sources, spoil]) => {
  const damaged = Array.from({ length: size }, () => spoil(pick(sources)));
  const judged = runXsh([
    {
      actors: [0],
      given: [...history, ...damaged].map(b => b.toString("base64")),
      steps: [history.map((_, i) => i), ...damaged.map((_, i) => [i + history.length])].map((changes, i) => ({
        kind: i ? "offer" : "deliver", replica: 0, key: "", actions: [], time: 0, changes,
      })),
    },
  ]);
  let survived = 0;
  for (const [i, chunk] of damaged.entries()) {
    const actual = judged[i + 1];
    if (actual.change !== "accepted") continue;
    survived += 1;
    const [doc] = A.applyChanges(A.applyChanges(A.init(), history)[0], [chunk]);
    const message = `${name}: ${chunk.toString("hex")}`;
    assert.deepEqual(actual, { ...view(doc, "accepted"), pending: 0 }, message);
    assert.doesNotThrow(() => A.load(A.save(doc)), message);
    assert.deepEqual(view(A.load(A.save(doc))), view(doc), message);
  }
  assert.ok(survived > 0 && survived < damaged.length);
  return `${survived} of ${size} with ${name}`;
});

// A full run has to reach the interesting cases.
if (count >= 40) assert.ok(totals.held > 0 && totals.heads > 0 && totals.conflicts > 0 && totals.unchanged > 0);

console.log(
  `${count} random list histories matched Automerge 3.6.0: ${totals.made} changes byte for byte, ` +
    `${views.length} states (${totals.heads} with several heads, ${totals.conflicts} with element conflicts, ` +
    `${totals.held} with changes held back), ${totals.delivered} deliveries, both imports ` +
    `and ${offers.length} crafted changes; ${histories.length} crafted register and column histories in ${arrivals.length} orders; ` +
    `of the damaged changes XSH took ${damage.join(", ")}, and Automerge took and reloaded all of these`,
);
