// Take changes apart and put them together, for the reference checks that damage them.
const assert = require("node:assert/strict");
const { createHash } = require("node:crypto");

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

// Ways to damage a change and make its checksum right again, with a source of
// random numbers.
function damaging(below, pick) {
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
  return { replaceBytes, editColumns };
}

module.exports = { damaging, putTogether, takeApart };
