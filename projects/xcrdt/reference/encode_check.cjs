// Independently verify XSH-encoded changes against the locked
// @automerge/automerge release and fixtures. Set NODE_PATH to the disposable
// node_modules directory from PARITY.md and run from projects/xcrdt:
//   node reference/encode_check.cjs
const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");

const A = require("@automerge/automerge");
const packagePath = path.resolve(path.dirname(require.resolve("@automerge/automerge")), "../..", "package.json");
assert.equal(JSON.parse(fs.readFileSync(packagePath, "utf8")).version, "3.6.0");

const root = path.resolve(__dirname, "..");
const scalar = value => new A.ImmutableString(value);

function xshChain(actor, key, first, second, timestamp) {
  const result = spawnSync(
    "xsh",
    ["reference/encode_probe.xsh", "chain", String(actor), key, first, second, String(timestamp)],
    {
      cwd: root,
      encoding: "utf8",
      env: { ...process.env, XSH_MODULE_PATH: "", XSH_PREPARED_CACHE: "off" },
    },
  );
  if (result.error) throw result.error;
  assert.equal(result.status, 0, `xsh encoding failed: ${result.stderr}`);
  const lines = result.stdout.split(/\r?\n/).map(line => line.trim()).filter(line => line.length > 0);
  assert.equal(lines.length, 2, `expected two encoded changes, got ${lines.length}`);
  return lines.map(line => {
    assert.match(line, /^(?:[0-9a-f]{2})+$/);
    return Buffer.from(line, "hex");
  });
}

function automergeChain(actor, key, first, second, timestamp) {
  const actorHex = actor.toString(16).padStart(2, "0");
  const previousNow = Date.now;
  Date.now = () => timestamp * 1000;
  try {
    const base = A.from({ [key]: scalar(first) }, actorHex);
    const next = A.change(A.clone(base, actorHex), doc => {
      doc[key] = scalar(second);
    });
    const baseChanges = A.getAllChanges(base).map(change => Buffer.from(change));
    const nextChanges = A.getAllChanges(next).map(change => Buffer.from(change));
    assert.equal(baseChanges.length, 1);
    assert.equal(nextChanges.length, 2);
    return { first: baseChanges[0], second: nextChanges[1], doc: next };
  } finally {
    Date.now = previousNow;
  }
}

function fixture(name) {
  return fs.readFileSync(path.join(root, "fixtures", "changes", name));
}

const cases = [
  {
    name: "fixture first write and overwrite",
    actor: 1,
    key: "x",
    first: "first",
    second: "left",
    timestamp: 1760000000,
    firstFixture: "single_first.bin",
    secondFixture: "branch_left.bin",
  },
  {
    name: "fixture second actor",
    actor: 2,
    key: "x",
    first: "second",
    second: "right",
    timestamp: 1760000000,
    firstFixture: "single_second.bin",
    secondFixture: "branch_right.bin",
  },
  {
    name: "fixture empty initial string",
    actor: 1,
    key: "x",
    first: "",
    second: "tail",
    timestamp: 1760000000,
    firstFixture: "blank.bin",
  },
  {
    name: "overwrite to empty string",
    actor: 2,
    key: "x",
    first: "second",
    second: "",
    timestamp: 1760000000,
  },
  {
    name: "UTF-8 key and values at zero timestamp",
    actor: 9,
    key: "clé",
    first: "café",
    second: "naïve",
    timestamp: 0,
  },
  {
    name: "high actor and negative timestamp",
    actor: 255,
    key: "k",
    first: "v",
    second: "w",
    timestamp: -1,
  },
];

for (const item of cases) {
  const [xshFirst, xshSecond] = xshChain(item.actor, item.key, item.first, item.second, item.timestamp);
  const expected = automergeChain(item.actor, item.key, item.first, item.second, item.timestamp);
  assert.deepEqual(xshFirst, expected.first, `${item.name}: first change bytes differ from Automerge`);
  assert.deepEqual(xshSecond, expected.second, `${item.name}: overwrite bytes differ from Automerge`);
  if (item.firstFixture) {
    assert.deepEqual(xshFirst, fixture(item.firstFixture), `${item.name}: first change differs from fixture`);
  }
  if (item.secondFixture) {
    assert.deepEqual(xshSecond, fixture(item.secondFixture), `${item.name}: overwrite differs from fixture`);
  }

  const firstDecoded = A.decodeChange(xshFirst);
  const secondDecoded = A.decodeChange(xshSecond);
  const actorHex = item.actor.toString(16).padStart(2, "0");
  assert.equal(firstDecoded.actor, actorHex);
  assert.equal(firstDecoded.seq, 1);
  assert.equal(firstDecoded.time, item.timestamp);
  assert.equal(firstDecoded.ops[0].value, item.first);
  assert.equal(secondDecoded.actor, actorHex);
  assert.equal(secondDecoded.seq, 2);
  assert.equal(secondDecoded.time, item.timestamp);
  assert.equal(secondDecoded.ops[0].value, item.second);
  assert.equal(secondDecoded.deps[0], firstDecoded.hash);

  const importedFirst = A.loadIncremental(A.init(), xshFirst);
  assert.equal(String(importedFirst[item.key]), item.first);
  const imported = A.loadIncremental(importedFirst, xshSecond);
  assert.equal(String(imported[item.key]), item.second);
  assert.equal(A.getConflicts(imported, item.key), undefined);
  assert.deepEqual(A.getHeads(imported), A.getHeads(expected.doc));
}

console.log(
  `XSH-encoded bytes matched ${cases.length} equivalent Automerge 3.6.0 change pairs and imported cleanly`,
);

require("./list_check.cjs");

require("./replica_check.cjs");
