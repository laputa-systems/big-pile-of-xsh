// Compare whole documents made by src/replica.xsh with the locked
// @automerge/automerge release, both ways, on seeded random histories of
// nested maps, lists and text, and on crafted and damaged changes. Set
// NODE_PATH as described in PARITY.md and run from projects/xcrdt:
//   node reference/replica_check.cjs [HISTORIES] [SEED]
const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { damaging, putTogether, takeApart } = require("./chunks.cjs");

const A = require("@automerge/automerge");
const { plan } = require("./plan.cjs");
const packagePath = path.resolve(path.dirname(require.resolve("@automerge/automerge")), "../..", "package.json");
assert.equal(JSON.parse(fs.readFileSync(packagePath, "utf8")).version, "3.6.0");

const root = path.resolve(__dirname, "..");
const count = Number(process.argv[2] ?? 30);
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
const hex = bytes => Buffer.from(bytes).toString("hex");
const randomActor = length => hex(Array.from({ length }, () => below(256)));

// A value as the XSH probe writes it, so that no number type gets lost.
function content(type, value) {
  if (type === "f64") {
    const data = Buffer.alloc(8);
    data.writeDoubleBE(value);
    return { type, text: hex(data) };
  }
  if (type === "bytes") return { type, text: hex(value) };
  if (type === "timestamp") return { type, text: String(Number(value)) };
  if (["map", "list", "text", "null"].includes(type)) return { type, text: "" };
  return { type, text: String(value) };
}

// The document as the XSH probe reports it: sorted heads, and for every object
// that is still held the conflict set of each key or element.
function view(doc, change = "") {
  const backend = A.getBackend(doc);
  const objects = {};
  const queue = [["_root", "map"]];
  const byId = (a, b) => {
    const [x, y] = [a, b].map(entry => entry.id.split("@"));
    return x[0] - y[0] || (x[1] < y[1] ? -1 : 1);
  };
  const entries = (object, at) =>
    backend.getAll(object, at).map(([type, value, id]) => {
      if (id !== undefined) return { id, ...content(type, value) };
      queue.push([value, type]);
      return { id: value, ...content(type) };
    }).sort(byId);
  for (const [object, type] of queue) {
    const shown = { type, fields: {}, elements: [] };
    if (type === "map") {
      for (const key of backend.keys(object)) shown.fields[key] = entries(object, key);
    } else {
      // Automerge counts text in UTF-16 units.
      for (let at = 0; at < backend.length(object); ) {
        const element = entries(object, at);
        shown.elements.push(element);
        at += type === "text" && element.at(-1).type === "str" ? element.at(-1).text.length : 1;
      }
    }
    objects[object] = shown;
  }
  return { change, heads: [...A.getHeads(doc)].sort(), objects };
}
// What `show` gives, without the types.
function plain(doc) {
  const convert = value => {
    if (typeof value === "bigint") return Number(value);
    if (value === null || typeof value !== "object") return value;
    if (A.isImmutableString(value)) return String(value);
    if (A.isCounter(value)) return value.value;
    if (value instanceof Date) return value.getTime();
    if (value instanceof Uint8Array) return hex(value);
    if (Array.isArray(value)) return value.map(convert);
    return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, convert(item)]));
  };
  return convert(doc);
}

const TEXTS = ["", "a", "a", "é", "日本", "😀", "x".repeat(40), "y".repeat(300)];
const KEYS = ["a", "b", "b", "c", "clé", ""];
const TIMES = [0, 1, -1, 1760000000, 2 ** 33];
// Values as Automerge's core takes them, with their type names.
const values = {
  str: () => pick(TEXTS),
  int: () => pick([0, 1, 1, -1, 63, 64, -64, -65, 2 ** 53 - 1, -(2 ** 53) + 1]),
  uint: () => pick([0, 1, 127, 128, 2 ** 53 - 1]),
  f64: () => pick([0.5, -1.25, 3, 1e300, 5e-324]),
  boolean: () => below(2) === 1,
  null: () => null,
  bytes: () => Uint8Array.from({ length: below(4) }, () => below(256)),
  timestamp: () => new Date(pick([0, 1760000000123, -1500])),
  counter: () => pick([0, 5, -5, 5]),
};
const totals = { changes: 0, operations: 0, delivered: 0, held: 0, heads: 0, conflicts: 0, deep: 0, objects: 0, unchanged: 0 };

// Edit the document and note the same edits for the probe. The edits go to
// Automerge's core, since the proxies of the JS library keep what they have
// read before a counter or text changes. Positions in text count scalars in
// the notes and UTF-16 units there.
const OBJECTS = { map: {}, list: [], text: "" };
function randomEdit(core, edits) {
  // Some object that the document shows, by its path.
  const seen = [];
  const walk = (object, type, where) => {
    seen.push([object, type, where]);
    if (type === "text") return;
    const steps = type === "map" ? core.keys(object) : [...Array(core.length(object)).keys()];
    for (const at of steps) {
      const [kind, value] = core.getWithType(object, at);
      if (kind in OBJECTS) walk(value, kind, [...where, at]);
    }
  };
  walk("_root", "map", []);
  const [object, type, where] = pick([seen[0], pick(seen), pick(seen), seen.at(-1)]);
  const place = steps => steps.map(at => (typeof at === "number" ? { key: null, at } : { key: at, at: 0 }));
  const note = (insert, at, ...contents) => edits.push({ insert, path: place([...where, at]), contents });
  const any = () => {
    const kind = pick([...Object.keys(values), "int", "counter", "str", "map", "map", "list", "list", "text"]);
    return [kind, values[kind]?.()];
  };
  if (type === "text") {
    const letters = Array.from(core.text(object));
    const at = below(letters.length + 1);
    const offset = letters.slice(0, at).join("").length;
    if (letters.length > at && below(3) === 0) {
      const gone = 1 + below(Math.min(3, letters.length - at));
      core.splice(object, offset, letters.slice(at, at + gone).join("").length);
      for (let i = 0; i < gone; i++) note(false, at, { type: "del", text: "" });
    } else {
      const text = pick(["h", "hé", "😀", "日本語", "word "]);
      core.splice(object, offset, 0, text);
      note(true, at, ...Array.from(text).map(letter => ({ type: "str", text: letter })));
    }
    return;
  }
  const at = type === "map" ? pick(KEYS) : below(core.length(object) + 1);
  if (type === "list" && (at === core.length(object) || below(3) === 0)) {
    const added = Array.from({ length: 1 + below(4) }, any);
    for (const [i, [kind, value]] of added.entries()) {
      if (kind in OBJECTS) core.insertObject(object, at + i, OBJECTS[kind]);
      else core.insert(object, at + i, value, kind);
    }
    note(true, at, ...added.map(([kind, value]) => content(kind, value)));
  } else if (core.getAll(object, at).some(([kind]) => kind === "counter") && below(3) !== 0) {
    const amount = pick([1, -1, 0, 70]);
    core.increment(object, at, amount);
    note(false, at, { type: "inc", text: String(amount) });
  } else if (below(4) === 0) {
    core.delete(object, at);
    note(false, at, { type: "del", text: "" });
  } else {
    const [kind, value] = any();
    if (kind in OBJECTS) core.putObject(object, at, OBJECTS[kind]);
    else core.put(object, at, value, kind);
    note(false, at, content(kind, value));
  }
}

const step = fields => ({ edits: [], time: 0, changes: [], replica: 0, ...fields });
function randomScenario() {
  const lengths = pick([[16, 16, 16, 16], [16, 16, 16, 16], [1, 2, 16, 20]]);
  const prefix = randomActor(3);
  // Some actors share their first bytes, so that all of them count in a tie.
  const actors = lengths.slice(0, 2 + below(3)).map(length => (length > 4 && below(2) ? prefix + randomActor(length - 3) : randomActor(length)));
  if (new Set(actors).size < actors.length) return randomScenario();
  const docs = actors.map(actor => A.init(actor));
  const steps = [];
  const expected = [];
  const changes = [];
  const seen = actors.map(() => new Set());
  const pendingOf = replica => {
    const applied = new Set(A.getAllChanges(docs[replica]).map(change => A.decodeChange(change).hash));
    return [...seen[replica]].filter(i => !applied.has(changes[i].hash)).length;
  };
  const deliver = (replica, order) => {
    [docs[replica]] = A.applyChanges(docs[replica], order.map(i => changes[i].bytes));
    for (const i of order) seen[replica].add(i);
    steps.push(step({ kind: "deliver", replica, changes: order }));
    expected.push({ ...view(docs[replica]), pending: pendingOf(replica) });
  };
  const all = () => [...changes.keys()];
  const rounds = 10 + below(20);
  for (let round = 0; round < rounds; round++) {
    const replica = round ? below(actors.length) : 0;
    if (round && below(3) === 0) {
      const some = shuffle(all()).slice(0, 1 + below(changes.length));
      deliver(replica, shuffle([...some, ...some.slice(0, below(3))]));
      continue;
    }
    now = pick(TIMES);
    const edits = [];
    const before = docs[replica];
    docs[replica] = A.change(before, doc => {
      for (let rest = 1 + below(12); rest > 0; rest--) randomEdit(A.getBackend(doc), edits);
    });
    if (docs[replica] === before) {
      // Automerge makes no change of edits that change nothing.
      totals.unchanged += 1;
      continue;
    }
    const bytes = A.getLastLocalChange(docs[replica]);
    const decoded = A.decodeChange(bytes);
    totals.operations += decoded.ops.length;
    changes.push({ bytes: Buffer.from(bytes), hash: decoded.hash });
    seen[replica].add(changes.length - 1);
    steps.push(step({ kind: "edit", replica, edits, time: now }));
    expected.push({ ...view(docs[replica], hex(bytes)), pending: pendingOf(replica) });
  }
  for (const replica of actors.keys()) {
    deliver(replica, shuffle([...all(), ...all().slice(0, below(4))]));
    assert.deepEqual(expected.at(-1).objects, expected.at(replica ? -3 : -1).objects);
    assert.equal(expected.at(-1).pending, 0);
    steps.push(step({ kind: "check", replica }));
    // The JS object of an edited document can miss an increment that the
    // document holds, so read a reloaded one.
    expected.push(plain(A.load(A.save(docs[replica]))));
  }
  return { scenario: { actors, given: [], steps }, expected, changes, doc: docs[0] };
}

function runXsh(scenarios) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "xcrdt-replica-"));
  const file = path.join(dir, "scenarios.json");
  fs.writeFileSync(file, JSON.stringify(scenarios));
  const result = spawnSync("xsh", ["reference/replica_probe.xsh", file], {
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

// XSH makes the same edits. Every change has to match Automerge's byte for
// byte, and every replica has to hold the same objects, heads and conflicts
// after every step.
const views = runXsh(runs.map(run => run.scenario));
let at = 0;
for (const [number, run] of runs.entries()) {
  const made = [];
  for (const [index, wanted] of run.expected.entries()) {
    const actual = views[at++];
    assert.deepEqual(actual, wanted, `scenario ${number}, step ${index}: ${JSON.stringify(run.scenario.steps[index])}`);
    if (run.scenario.steps[index].kind === "check") continue;
    if (actual.change) {
      made.push(Buffer.from(actual.change, "hex"));
      totals.changes += 1;
    } else {
      totals.delivered += run.scenario.steps[index].changes.length;
    }
    if (actual.pending) totals.held += 1;
    if (actual.heads.length > 1) totals.heads += 1;
    const held = Object.values(actual.objects);
    totals.objects = Math.max(totals.objects, held.length);
    if (held.flatMap(object => [...Object.values(object.fields), ...object.elements]).some(entries => entries.length > 1)) totals.conflicts += 1;
  }
  // Automerge loads the bytes XSH made, in shuffled order with repeats.
  const wanted = view(run.doc);
  const again = made.slice(0, below(made.length + 1));
  let loaded = A.init();
  for (const change of shuffle([...made, ...again])) loaded = A.loadIncremental(loaded, change);
  assert.deepEqual(view(loaded), wanted, `scenario ${number}: loadIncremental`);
  assert.deepEqual(view(A.load(A.save(loaded))), wanted, `scenario ${number}: reload`);
}
assert.equal(at, views.length);

// XSH imports the changes Automerge made, one at a time in shuffled order
// with repeats, and writes each of them again.
const imports = runs.map(run => {
  const order = run.changes.map((_, index) => index);
  const steps = shuffle([...order, ...order.slice(0, below(5))]).map(index => step({ kind: "deliver", changes: [index] }));
  return { actors: ["00"], given: run.changes.map(change => change.bytes.toString("base64")), steps };
});
const imported = runXsh(imports);
at = 0;
for (const [number, run] of runs.entries()) {
  at += imports[number].steps.length;
  assert.deepEqual(imported[at - 1], { ...view(run.doc), pending: 0 }, `scenario ${number}: import`);
}
assert.equal(at, imported.length);

// Files of changes: XSH reads one made of Automerge's changes, and Automerge
// loads the one that XSH writes, which holds the same changes.
const files = runXsh(runs.map(run => ({
  actors: ["00"],
  given: [Buffer.concat(shuffle(run.changes).map(change => change.bytes)).toString("base64")],
  steps: [step({ kind: "load", changes: [0] }), step({ kind: "save" })],
})));
for (const [number, run] of runs.entries()) {
  const [read, written] = files.slice(number * 2, number * 2 + 2);
  const wanted = view(run.doc);
  assert.deepEqual(read, { ...wanted, pending: 0 }, `scenario ${number}: file read`);
  assert.deepEqual({ ...written, change: "" }, read, `scenario ${number}: file read again`);
  const loaded = A.load(Buffer.from(written.change, "hex"));
  assert.deepEqual(view(loaded), wanted, `scenario ${number}: file loaded`);
  const hashes = doc => A.getAllChanges(doc).map(change => A.decodeChange(change).hash).sort();
  assert.deepEqual(hashes(loaded), hashes(run.doc), `scenario ${number}: changes of the file`);
}
assert.equal(files.length, runs.length * 2);

const permutations = items =>
  items.length < 2 ? [items] : items.flatMap((item, i) => permutations(items.toSpliced(i, 1)).map(rest => [item, ...rest]));
const base64 = bytes => Buffer.from(bytes).toString("base64");
const history = doc => A.getAllChanges(doc).map(change => Buffer.from(change));
const lastChange = doc => Buffer.from(A.getLastLocalChange(doc));
const inCore = (doc, action) => A.change(doc, draft => { action(A.getBackend(draft)); });

// Writing to a place in conflict: every kind of value over every kind of
// winner, with one or two losers, in a map and in a list. Where the winner
// already has the value, Automerge deletes the losers instead.
now = 0;
const samples = [
  ["str", "5"], ["int", 5], ["uint", 5], ["f64", 5], ["f64", 0], ["f64", -0], ["counter", 5], ["timestamp", new Date(5)],
  ["boolean", true], ["null", null], ["bytes", new Uint8Array([5])],
];
const ground = inCore(A.init("01"), core => {
  core.put("_root", "k", "z", "str");
  core.insert(core.putObject("_root", "l", []), 0, "z", "str");
});
const kept = { deletions: 0, writes: 0 };
const contests = [];
for (const spot of ["map", "list"]) {
  const target = core => (spot === "map" ? ["_root", "k"] : [core.getWithType("_root", "l")[1], 0]);
  const where = spot === "map" ? [{ key: "k", at: 0 }] : [{ key: "l", at: 0 }, { key: null, at: 0 }];
  const contest = (held, edits) => {
    let doc = A.clone(ground, "09");
    for (const [i, [type, value]] of held.entries()) {
      doc = A.merge(doc, inCore(A.clone(ground, `0${i + 2}`), core => core.put(...target(core), value, type)));
    }
    const given = history(doc);
    const after = inCore(doc, core => {
      for (const [type, value] of edits) {
        if (type === "inc") core.increment(...target(core), value);
        else core.put(...target(core), value, type);
      }
    });
    const bytes = lastChange(after);
    kept[A.decodeChange(bytes).ops.at(-1).action === "del" ? "deletions" : "writes"] += 1;
    contests.push({
      name: `${spot} ${JSON.stringify([held, edits])}`,
      wanted: { ...view(after, hex(bytes)), pending: 0 },
      scenario: {
        actors: ["09"],
        given: given.map(base64),
        steps: [
          step({ kind: "deliver", changes: [...given.keys()] }),
          step({ kind: "edit", edits: edits.map(([type, value]) => ({ insert: false, path: where, contents: [content(type, value)] })) }),
        ],
      },
    });
  };
  for (const losers of [[["int", 5]], [["str", "5"], ["int", 5]]]) {
    for (const winner of samples) {
      for (const written of samples) contest([...losers, winner], [written]);
      contest([...losers, winner], [winner, ["int", 9]]);
    }
    contest([...losers, losers[0]], [losers[0]]);
  }
  // A counter shows its start with all increments, and that is compared.
  for (const written of [5, 2]) contest([["counter", 1], ["counter", 2]], [["inc", 3], ["counter", written]]);
}
for (const [i, actual] of runXsh(contests.map(({ scenario }) => scenario)).entries()) {
  if (i % 2) assert.deepEqual(actual, contests[(i - 1) / 2].wanted, contests[(i - 1) / 2].name);
}
assert.ok(kept.deletions > 50 && kept.writes > 50);

// Increments whose sum leaves 64 bits, in every order. Automerge adds modulo
// 2^64, so all orders agree.
const tally = inCore(A.init("01"), core => core.put("_root", "c", 0, "counter"));
const increments = [2 ** 62, 2 ** 62, -(2 ** 62), -3].map((value, i) =>
  Buffer.from(A.encodeChange({
    actor: `0${i + 2}`, seq: 1, startOp: 2, time: 0, message: null, deps: A.getHeads(tally),
    ops: [{ action: "inc", obj: "_root", key: "c", value, pred: ["1@01"] }],
  })));
const orders = permutations([1, 2, 3, 4]);
const sums = runXsh(orders.map(order => ({
  actors: ["00"],
  given: [...history(tally), ...increments].map(base64),
  steps: [...[[0], ...order.map(i => [i])].map(changes => step({ kind: "deliver", changes })), step({ kind: "check" })],
})));
let wrapped = 0;
for (const [i, order] of orders.entries()) {
  for (let n = 0; n <= order.length; n++) {
    const [doc] = A.applyChanges(A.clone(tally), order.slice(0, n).map(i => increments[i - 1]));
    const wanted = view(A.load(A.save(doc)));
    assert.deepEqual(sums[i * 6 + n], { ...wanted, pending: 0 }, `increments in order ${order.slice(0, n)}`);
    if (order.slice(0, n).join().match(/^(1,2|2,1)$/)) wrapped += Number(wanted.objects._root.fields.c[0].text) < 0;
  }
}
assert.ok(wrapped > 0);

// Changes without operations, in every order, and an edit on top of them.
const plainStart = inCore(A.init("01"), core => core.put("_root", "a", 1, "int"));
const blank = A.emptyChange(A.emptyChange(A.clone(plainStart, "02"), { message: "nothing", time: 7 }));
const third = inCore(blank, core => core.put("_root", "b", 2, "int"));
const top = inCore(A.emptyChange(A.clone(third, "03")), core => core.put("_root", "a", 3, "int"));
const sparse = history(top);
assert.deepEqual(sparse.map(bytes => A.decodeChange(bytes).ops.length), [1, 0, 0, 1, 0, 1]);
const sparseOrders = permutations([...sparse.keys()].slice(0, 5));
const onTop = inCore(A.clone(top, "02"), core => core.put("_root", "b", 4, "int"));
const sparseSteps = 7;
for (const [i, actual] of runXsh(sparseOrders.map(order => ({
  actors: ["02"],
  given: sparse.map(base64),
  steps: [
    ...[...order, 5].map(i => step({ kind: "deliver", changes: [i] })),
    step({ kind: "edit", edits: [{ insert: false, path: [{ key: "b", at: 0 }], contents: [{ type: "int", text: "4" }] }] }),
  ],
}))).entries()) {
  if (i % sparseSteps === 5) assert.deepEqual(actual, { ...view(top), pending: 0 });
  if (i % sparseSteps === 6) assert.deepEqual(actual, { ...view(onTop, hex(lastChange(onTop))), pending: 0 });
}

function attempt(action) {
  try {
    action();
    return true;
  } catch {
    return false;
  }
}

// Changes no editor makes, on one shared base. Each row says whether Automerge
// takes the change and shows the result, whether it can then save and reload
// the document, and whether XSH takes it.
now = 0;
const [one, two, three] = ["11", "22", "33"].map(byte => byte.repeat(16));
const base = A.change(A.init(one), { message: "a message" }, doc => {
  doc.map = { inner: [1, { deep: scalar("v") }], count: new A.Counter(3) };
  doc.list = [scalar("a"), new A.Counter(5), []];
  doc.text = "hé😀";
  doc.odd = [Infinity, -Infinity, 0.1, new Date(0), new Uint8Array([0, 255])];
});
const second = A.change(A.clone(base, two), doc => {
  doc.map.count.increment(2);
  doc.list[0] = scalar("b");
});
const ids = {};
for (const op of A.decodeChange(history(base)[0]).ops.map((op, i) => ({ ...op, id: `${i + 1}@${one}` }))) {
  if (op.obj === "_root") ids[op.key] = op.id;
  else if (op.obj === ids.map) ids[`map.${op.key}`] = op.id;
  else if (op.obj === ids.list) (ids.elements ??= []).push(op.id);
}
const [baseHash, secondHash] = history(second).map(bytes => A.decodeChange(bytes).hash);
const startOp = 100;
const craft = (op, change = {}) =>
  Buffer.from(A.encodeChange({
    actor: three, seq: 1, startOp, time: 0, message: null, deps: [secondHash],
    ops: [{ action: "set", obj: "_root", key: "x", value: "v", pred: [], ...op }], ...change,
  }));
const local = action => Buffer.from(A.getLastLocalChange(A.change(A.clone(second, three), doc => { action(doc); })));
const inList = { obj: ids.list, key: undefined, elemId: ids.elements[0], pred: [`${A.decodeChange(history(second)[1]).startOp + 1}@${two}`] };
const offers = [
  ["control", craft({}), true, true, true],
  ["write in a nested map", craft({ obj: ids.map }), true, true, true],
  ["write by another author replaced", craft(inList), true, true, true],
  ["increment", craft({ action: "inc", obj: ids.map, key: "count", value: 1, pred: [ids["map.count"]] }), true, true, true],
  ["increment of a value that is no counter", craft({ action: "inc", ...inList, value: 1 }), true, true, false],
  ["counter in a nested list", craft({ action: "inc", ...inList, elemId: ids.elements[1], value: 1, pred: [ids.elements[1]] }), true, true, true],
  ["replaced value of the dependencies", craft({ ...inList, pred: [ids.elements[0]] }), true, true, true],
  ["predecessor outside its history", craft(inList, { deps: [baseHash] }), true, true, false],
  ["predecessor of another element", craft({ ...inList, elemId: ids.elements[1] }), false, false, false],
  ["predecessor of another key", craft({ pred: [ids.map] }), false, false, false],
  ["predecessor in another map", craft({ obj: ids.map, key: "list", pred: [ids.list] }), true, false, false],
  ["increment as a predecessor", craft({ obj: ids.map, key: "count", pred: [`${A.decodeChange(history(second)[1]).startOp}@${two}`] }), true, true, false],
  ["unknown object", craft({ obj: `90@${one}` }), false, false, false],
  ["value as an object", craft({ obj: ids.elements[0] }), false, false, false],
  ["object made by a later operation", craft({ obj: `100@${three}` }), false, false, false],
  ["key in a list", craft({ obj: ids.list }), false, false, false],
  ["element in a map", craft({ obj: ids.map, key: undefined, elemId: "_head", insert: true }), true, true, false],
  ["element of another list", craft({ obj: ids.text, key: undefined, elemId: ids.elements[0], insert: true }), false, false, false],
  ["object in text", craft({ action: "makeMap", obj: ids.text, key: undefined, elemId: "_head", insert: true, value: undefined }), true, true, true],
  ["object replacing a value", craft({ action: "makeList", ...inList, value: undefined }), true, true, true],
  ["deletion of an object", craft({ action: "del", key: "map", value: undefined, pred: [ids.map] }), true, true, true],
  ["write in a deleted object", craft({}, { ops: [
    { action: "del", obj: "_root", key: "map", pred: [ids.map] }, { action: "set", obj: ids.map, key: "x", value: 1, datatype: "int", pred: [] },
  ] }), true, true, true],
  ["table", craft({ action: "makeTable", value: undefined }), false, false, false],
  ["NaN", local(doc => doc.x = NaN), true, true, false],
  ["unsigned value past 63 bits", local(doc => A.getBackend(doc).put("_root", "x", 2n ** 63n, "uint")), true, true, false],
  ["mark", local(doc => A.mark(doc, ["text"], { start: 0, end: 1, expand: "both" }, "bold", true)), true, true, false],
  ["message", Buffer.from(A.getLastLocalChange(A.change(A.clone(second, three), { message: "héllo" }, doc => { doc.x = 1; }))), true, true, true],
  ["counter behind its history", craft({}, { startOp: 5 }), true, false, false],
  ["counter at the limit", craft({}, { startOp: 2 ** 32 - 2 }), true, false, true],
  ["counter past the limit", craft({}, { startOp: 2 ** 32 - 1 }), false, false, false],
  ["repeated dependency", craft({}, { deps: [secondHash, secondHash] }), true, true, false],
  ["dependency on a change and its ancestor", craft({}, { deps: [baseHash, secondHash].sort() }), true, true, true],
  ["skipped sequence", craft({}, { seq: 2 }), false, false, false],
  ["forked sequence", craft({}, { actor: two }), false, false, false],
  ["empty change", lastChange(A.emptyChange(A.clone(second, three))), true, true, true],
  ["message past 1 MiB", lastChange(A.change(A.clone(second, three), { message: "m".repeat(2 ** 20 + 1) }, doc => { doc.x = 1; })), true, true, true],
  ["update of an element without a predecessor", craft({ ...inList, pred: [] }), true, true, false],
  ["own history not named", craft({}, { actor: two, seq: 2, deps: [baseHash] }), true, false, false],
];
const probe = given => runXsh([{
  actors: ["00"],
  given: [...history(second), ...given].map(base64),
  steps: [[0, 1], ...given.map((_, i) => [i + 2])].map((changes, i) => step({ kind: i ? "offer" : "deliver", changes })),
}]);
const offered = probe(offers.map(([, bytes]) => bytes));
assert.deepEqual(offered[0], { ...view(second), pending: 0 });
const shared = A.applyChanges(A.init(), history(second))[0];
for (const [i, [name, bytes, taken, reloads, xsh]] of offers.entries()) {
  const offer = () => {
    const [doc] = A.applyChanges(A.clone(shared), [bytes]);
    assert.equal(A.getAllChanges(doc).length, 3);
    return doc;
  };
  assert.equal(attempt(() => view(offer())), taken, `Automerge taking: ${name}`);
  assert.equal(attempt(() => assert.deepEqual(view(A.load(A.save(offer()))), view(offer()))), reloads, `Automerge reloading: ${name}`);
  assert.equal(offered[i + 1].change === "accepted", xsh, `XSH taking: ${name}`);
  if (xsh) assert.deepEqual(offered[i + 1], { ...view(offer(), "accepted"), pending: 0 }, name);
}

// Damaged changes with the checksum made right again. Whatever XSH takes,
// Automerge has to take, show and reload with the same result. XSH may refuse
// more.
const { replaceBytes, editColumns } = damaging(below, pick);
const rich = [
  A.change(A.clone(second, three), doc => {
    doc.map.count.increment(4);
    doc.list[0] = scalar("c");
    doc.list[2].push(null, true, new A.Uint(300), {});
    doc.map.inner[1].deep = { x: 1.5 };
    delete doc.map.inner[0];
    A.splice(doc, ["text"], 1, 1, "abc");
  }),
  A.change(A.clone(second, "0d"), doc => {
    doc.map.count = scalar("no counter");
    doc.list.insertAt(1, scalar("one"), scalar("two"), new Uint8Array([1]));
    doc.other = { list: [new Date(5)] };
  }),
].map(doc => Buffer.from(A.getLastLocalChange(doc)));
for (const chunk of rich) assert.deepEqual(putTogether(takeApart(chunk)), chunk);
const damage = [["replaced bytes", replaceBytes], ["damaged columns", editColumns]].map(([name, spoil]) => {
  const damaged = Array.from({ length: 1500 }, () => spoil(pick(rich)));
  const judged = probe(damaged).slice(1);
  let survived = 0;
  for (const [i, chunk] of damaged.entries()) {
    if (judged[i].change !== "accepted") continue;
    survived += 1;
    const message = `${name}: ${hex(chunk)}`;
    const [doc] = A.applyChanges(A.clone(shared), [chunk]);
    assert.deepEqual(judged[i], { ...view(doc, "accepted"), pending: 0 }, message);
    assert.deepEqual(view(A.load(A.save(doc))), view(doc), message);
  }
  assert.ok(survived > 0 && survived < damaged.length);
  return `${survived} of ${damaged.length} with ${name}`;
});

// The demo prints the same documents, heads and conflicts as Automerge has.
now = 1760000000;
const { ana, ben, both, settled } = plan();
const titles = A.getConflicts(both, "title");
const report = (name, doc) => [
  `${name}: ${JSON.stringify(sorted(plain(doc)))}`,
  `${name} heads: ${[...A.getHeads(doc)].sort().join(" ")}`,
];
const sorted = value =>
  value === null || typeof value !== "object" ? value
    : Array.isArray(value) ? value.map(sorted)
      : Object.fromEntries(Object.keys(value).sort().map(key => [key, sorted(value[key])]));
const demo = spawnSync("xsh", ["demo/offline.xsh"], {
  cwd: root,
  encoding: "utf8",
  env: { ...process.env, XSH_MODULE_PATH: "", XSH_PREPARED_CACHE: "off" },
});
assert.equal(demo.status, 0, demo.stderr);
assert.deepEqual(demo.stdout.trimEnd().split("\n"), [
  ...report("Ana offline", ana),
  ...report("Ben offline", ben),
  ...report("Both", both),
  ...Object.entries(titles).map(([id, value]) => `title by ${id}: ${value}`),
  ...report("Settled", settled),
]);

if (count >= 30) assert.ok(totals.held > 0 && totals.heads > 0 && totals.conflicts > 0 && totals.objects > 5);
console.log(
  `${count} random document histories matched Automerge 3.6.0: ${totals.changes} changes with ${totals.operations} operations byte for byte, ` +
    `${views.length} states (${totals.heads} with several heads, ${totals.conflicts} with conflicts, ${totals.held} with changes held back, ` +
    `up to ${totals.objects} objects), ${totals.delivered} deliveries, both imports, ${runs.length} files read and written, ` +
    `${contests.length} writes to conflicts (${kept.deletions} of the value shown), ${orders.length} orders of increments past 64 bits, ` +
    `${sparseOrders.length} orders of changes without operations and ${offers.length} crafted changes; ` +
    `of the damaged changes XSH took ${damage.join(" and ")}, and Automerge took and reloaded all of these; the demo printed what Automerge holds`,
);
