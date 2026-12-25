# XSH feedback index

Single index of XSH findings and dispositions.
Lane-local detail (repros, workarounds, proposed contracts) lives in each
lane's `FEEDBACK.md`; this index deduplicates across lanes. No entry here is
an upstream issue until a producer owner accepts it — duplicates are merged,
not refiled.

Original reproduction pin `release-8a71ca7db861e02176a6e5151621bd10395ed588`
(xsh + xsht). See [the root lock](../sources.lock.json) for the current pair. Initial reports 2026-12-20 on
aarch64-apple-darwin unless noted. Integration owner: coordinator.

## Consolidated findings

| # | Deficiency | Lanes | Class | Severity | Producer issue | Status |
|---|------------|-------|-------|----------|---------------|--------|
| FB-1 | No shift/bitwise operators on `Int`; `bit_and`/`bit_or` reject negatives | xarrow, xgrpc, xpg, xwasm | missing primitive | high | [XSH #945](https://github.com/laputa-systems/xsh/pull/945) | consumed in `763c36a8` |
| FB-2 | Integer pack rejects negatives. Unpack uses signed interpretation only at width 8 | xarrow, xgrpc, xpg, xwasm | missing primitive | high | [XSH #932](https://github.com/laputa-systems/xsh/pull/932) | consumed in `867789772` |
| FB-3 | No float pack / float→bits primitive (`unpack_float` only) | xarrow, xgrpc, xwasm | missing primitive | high | [XSH #932](https://github.com/laputa-systems/xsh/pull/932) | consumed in `867789772` |
| FB-4 | `UInt` exists. Full unsigned 64-bit wire range exceeds the `Int` result of `parse_uint` | xarrow, xgrpc, xwasm | semantic limitation | medium | — | recorded, unfiled |
| FB-5 | `Bytes` not indexable/mutable; `byte_at` → `Int?` | xarrow, xpg, xwasm | missing primitive | medium | [XSH #944](https://github.com/laputa-systems/xsh/pull/944) | concat copies consumed in `763c36a8`, mutable storage still open. Slices share storage. xwasm now stores in constant time on a map of eight-byte cells; its [measurements](../projects/xwasm/FEEDBACK.md) say what a byte buffer would have to beat |
| FB-6 | [A send that times out says how much it sent only in the text of its message](../projects/xnats/FEEDBACK.md). A documented count, as a field of the timeout or a write-once method, would make resumable writes safe. Waiting on several sockets at once is still missing too: 256 idle connections cost the poll loop 512 ms of CPU per second, against 1.1 ms for nats-server | xnats | missing primitive | high | — | [XSH #1353](https://github.com/laputa-systems/xsh/pull/1353) adds `net.wait_ready`, which waits on any number of connections and listeners, and `send_some`, which returns how much was sent. consumed in `be6de066`. The broker with 256 idle connections went from 531 to 14 ms of CPU per second |
| FB-7 | [Internal HTTP/2 client negotiation lacks public streams, trailers and server support](../projects/xgrpc/FEEDBACK.md). The linked client can already speak cleartext HTTP/2; response trailers and a protocol choice per request would allow a unary gRPC client | xgrpc | missing primitive | blocker for xgrpc L2 | — | [XSH #1375](https://github.com/laputa-systems/xsh/pull/1375), consumed in `be6de066`: `Http2Connection` over a connection the script opened, for both sides, on Smolith's HTTP/2 engine. A gRPC layer in XSH exchanged unary, download, upload and 20 concurrent two-way calls with gRPC for Go, as client and as server, over TLS and cleartext |
| FB-8 | Two calls are missing for PostgreSQL logins: PBKDF2 with HMAC-SHA-256, and upgrading a connected socket to TLS as a client (`tls_accept` is server-only). HMAC, constant-time comparison and secure random bytes exist | xpg | missing primitive | high | — | [XSH #1353](https://github.com/laputa-systems/xsh/pull/1353) adds `TcpConnection.tls_connect` and `crypto.pbkdf2_hmac_sha256`, consumed in `be6de066` |
| FB-9 | [Result arm loses the index type during lowering](../projects/xwasm/FEEDBACK.md#f7--result-arm-loses-the-index-type-during-lowering) | xwasm | bug | high | [XSH #930](https://github.com/laputa-systems/xsh/pull/930) | consumed in `7c95adff2` |
| FB-10 | Explicit call plus implicit invocation of main, top level runs once | xnats | usage | closed | — | withdrawn after control run |
| FB-11 | Qualified enum pattern with two bindings | xgrpc, xwasm | tooling | medium | [XSH #931](https://github.com/laputa-systems/xsh/pull/931) | consumed in `7c95adff2` |
| FB-12 | `?`/`??` and error-family strictness friction; `with` requires `fs` effect | xnats, xpg, xwasm | tooling | low | — | recorded, unfiled |
| FB-13 | [Result error conversion fails generic inference](../projects/xgrpc/FEEDBACK.md#f-08--inference-for-a-result-error-conversion) | xgrpc | inference | medium | [XSH #930](https://github.com/laputa-systems/xsh/pull/930) | consumed in `7c95adff2` |
| FB-14 | Only `recv` lacks explicit timeout-0 poll wording. `accept` and EOF are documented | xnats | docs | medium | — | recorded, unfiled |
| FB-16 | `proc main()` without parameters, given script arguments, reports `runtime.compact-unsupported-main` instead of an arity error. Repro: `xsh r.xsh -- x` exits 3 | xmcp | diagnostics | low | — | recorded, unfiled |
| FB-17 | Concatenating a list of records that hold a `proc` field passes `xsht check` but fails at run time with `compact.indexed-build` (`ExprBinary`, `List[Record]`). The [repro](https://github.com/laputa-systems/xmcp/pull/8) has five lines on `763c36a8` | xmcp | bug | medium | XSH-551 | fixed in XSH #958, released in `6c3cd5e9` |
| FB-18 | `xsht runtime-stats` reports `execution.live_bytes` that grow about 7.7 KB per item for a queue-fed `par-map`, while RssAnon stays flat. It reached 511 MB at 65,536 items with 2.6 MB RSS. A list-fed `par-map` and a plain loop report 0. Repro: [queue-fed par-map](#runtime-stats-live-bytes) | xmcp | tooling | medium | XSH-552 | documented in `fefd5975`: `xsht runtime-stats --help` says that live bytes are a thread-local balance that misses memory freed by another thread. Peak RSS stays at 20 MB while it reports 65 MB. A process-wide count is a possible addition (XSH-552), not a repair |
| FB-19 | [`Float` has no `acos`, `asin` or `atan`; the `atan2` identity differed from libm `acos` by one ulp and flipped one H3 resolution-0 cell](../projects/xgeo/FEEDBACK.md#f-01--float-has-no-acos-missing-primitive-low) | xgeo | missing primitive | low | [XSH #968](https://github.com/laputa-systems/xsh/pull/968), [#969](https://github.com/laputa-systems/xsh/pull/969) | closed: fixed in XSH #968 (`e1b8d686`) and #969, released in `79e4386f`; xgeo calls `acos` and `atan`, no excused row, 27,152 of 27,152 match |
| FB-15 | [Apparent 2 MiB startup RSS rise from `867789772` to `763c36a8`](#measuring-peak-rss) | all | measurement | closed | — | withdrawn: page-cache artifact |
| FB-20 | [A call that misses the scalar call plan costs 10,000 to 17,000 instructions; a scalar-plan call costs 400](#call-and-construction-cost) | xmcp | performance | high | XSH-558, [XSH #982](https://github.com/laputa-systems/xsh/pull/982) | reduced in `fefd5975` and `547ec45a`, the 3× target is [unmet](#call-and-construction-cost) |
| FB-21 | [Constructing a record costs 12,000 instructions for three fields, 19,000 for five, and 29,000 when two of the five take defaults](#call-and-construction-cost) | xmcp | performance | medium | XSH-558, [XSH #982](https://github.com/laputa-systems/xsh/pull/982) | reduced in `fefd5975` and `547ec45a`, the 3× target is [unmet](#call-and-construction-cost) |
| FB-22 | [A `proc` called through a record field costs 1.9 times the same call by name](#call-and-construction-cost) | xmcp | performance | medium | XSH-558, [XSH #982](https://github.com/laputa-systems/xsh/pull/982) | reduced in `fefd5975` and `547ec45a`, the 3× target is [unmet](#call-and-construction-cost) |
| FB-23 | [`if let w = a.b.c { return f(a, w) }` with an optional `proc` field `c` fails at run time with `compact.indexed-build` after `xsht check` passes](#optional-proc-field-in-a-nested-if-let) | xmcp | bug | medium | XSH-559, [XSH #995](https://github.com/laputa-systems/xsh/pull/995) | consumed in `547ec45a`: this script and the same test through `guard` or an early return run (XSH-563) |
| FB-24 | [`xsht profile` records nothing for code that a queue-fed `par-map` runs](#profiling-a-queue-fed-par-map) | xmcp | tooling | medium | XSH-560 | consumed in `fefd5975`: the XMCP server profile now lists `perform` and what it calls |
| FB-25 | [`Bytes.hex()` has no inverse, while `Bytes.base64()` has `Str.base64_decode()`](#reading-a-hex-digest) | xcrdt | missing primitive | medium | — | open on `547ec45a` |
| FB-26 | [`half(4) == Ok(expected)` is a type error when the error type is an enum: `Ok` and `Err` ignore the type of the other operand, `.Variant` uses it](../projects/xgeo/FEEDBACK.md#f-02--ok-and-err-ignore-the-other-operand-of--inference-low) | xgeo, xical | inference | medium | — | open on `547ec45a` |
| FB-27 | [Two record literal shapes lose the expected type](#record-literals-that-lose-the-expected-type): a nested list whose records differ in an optional field, and `{}` for a `Map` field in a spread. The first reports "expected List[Record], found List[Record]" | xcrdt | inference | low | — | open on `547ec45a` |
| FB-28 | A failed `assert a == b` on two Results prints `left: Result`, `right: Result`. Records, lists and optionals print their content | xical | diagnostics | low | — | [XSH #1197](https://github.com/laputa-systems/xsh/pull/1197), consumed in `547ec45a`. A failed comparison prints `Ok(1)`, `Err(Fault.Missing(path: "/a"))` or `Line(3, "x")` |
| FB-29 | `{name.upper(): 1 for name in names}` is answered with "write `set.from([])`". The fix is `[name.upper()]: 1` | xical | diagnostics | low | — | [XSH #1197](https://github.com/laputa-systems/xsh/pull/1197), consumed in `547ec45a`. The message says that a computed key needs brackets and shows them |
| FB-30 | [Passing a `Map` or `List` local to a function and then storing into it walks the whole collection on every store](#storing-after-a-call) | xwasm, xnats | performance | high | — | [XSH #1031](https://github.com/laputa-systems/xsh/pull/1031), consumed in `547ec45a` |
| FB-31 | A `match` on an enum value tests its arms in order, about 1,430 instructions for each arm passed over. An interpreter loop over 180 opcodes pays for it on every step | xwasm | performance | medium | — | [XSH #1042](https://github.com/laputa-systems/xsh/pull/1042), consumed in `547ec45a` |
| FB-32 | [Two list shapes pass type checking and fail in `compact.indexed-build`](#lists-the-verifier-refuses): a list literal returned as `Any`, and an empty list field inside a comprehension that a constructor takes | xwasm, XSH tests | bug | medium | — | [XSH #1031](https://github.com/laputa-systems/xsh/pull/1031), consumed in `547ec45a` |
| FB-33 | `bytes.unpack_signed` costs 15,838 instructions and 13 allocations per number, `Bytes.byte_at` 1,136 and none. A columnar decode spends about 40% of its instructions there. One call that converts a whole buffer would help more than mutable bytes | xarrow | performance | medium | — | [XSH #1125](https://github.com/laputa-systems/xsh/pull/1125), consumed in `547ec45a`. In-place conversion cuts a number by 63%; a call that converts a whole buffer would be new API |
| FB-34 | The same loop over a list costs about nine times as much when the function's parameter type is inferred: 17,500 against 1,900 instructions per item. No diagnostic says so | xarrow | performance | medium | — | [XSH #1197](https://github.com/laputa-systems/xsh/pull/1197), consumed in `547ec45a`. A loop over an inferred parameter costs what the annotated one costs: 11,910 to 1,379 instructions per item (annotated: 1,379) |
| FB-35 | `range(end)` counts down when `end` is negative, so `range(-1)` yields `0`, and `range(2, 0)` yields `2, 1`. The formal cases define this, the API reference does not mention it. It caused a wrong numeric value in xpg | xpg | docs | medium | — | [XSH #1197](https://github.com/laputa-systems/xsh/pull/1197), consumed in `547ec45a`. The specification (13.2) says that a range counts down when its end is below its start |
| FB-36 | Three diagnostics mislead: a bare `fail` arm in a bound `match` reports a missing `,` instead of asking for braces; a refused f-string over a comprehension also reports its loop name as unresolved; `lint.prefer-inferred-variant` asks for an edit that no longer parses when the variant starts a line | xpg, xgrpc | diagnostics | low | — | the `fail` arm is fixed by [XSH #1197](https://github.com/laputa-systems/xsh/pull/1197), consumed in `547ec45a`. The other two are open on `547ec45a` |
| FB-37 | `m.get(key)`, even with its result dropped, makes the next `m[key] += [x]` copy the list, so grouping items by key takes quadratic time. `key not in m` does not. 8,000 items cost 2,295 M instructions against 59 M ([F-10](../projects/xgrpc/FEEDBACK.md)) | xgrpc | performance | high | — | [XSH #1125](https://github.com/laputa-systems/xsh/pull/1125), consumed in `547ec45a`. Grouping is linear: 41.6 M instructions for 2,000 items and 74 M for 4,000, against 72 M and 206 M on `fefd5975` |
| FB-38 | Returning an error value inside the `if let` that matched one of its variants fails `xsht check` with `compact.indexed-build`, reported at line 1 ([entry 11](../projects/xpg/FEEDBACK.md)) | xpg | bug | medium | — | [XSH #1197](https://github.com/laputa-systems/xsh/pull/1197), consumed in `547ec45a`. A variant test narrows a value typed by its family, also from a pattern with fields |
| FB-39 | No call reads or keeps the sign and payload bits of a NaN; `pack_float` writes one canonical NaN, so a Protobuf message with another NaN changes when it is written back ([F-11](../projects/xgrpc/FEEDBACK.md)) | xgrpc | missing API | low | — | open on `547ec45a` |
| FB-40 | Returning a record, or assigning it to a variable, walks every entry of the maps in it, about 43 instructions each; passing it costs a constant ([reproduction](#walking-the-maps-of-a-returned-record)) | xcrdt | performance | high | — | [XSH #1125](https://github.com/laputa-systems/xsh/pull/1125), consumed in `547ec45a`. It looks only when a resource could move: 61,300 to 6,000 instructions per return of a 1,000-entry state |
| FB-41 | A small `pure` call costs 1,309 instructions from `Int` to `Int` and about 8,900 when it takes or returns `Float` or reads a `const` list, against 2,300 to 3,100 inline ([F-04](../projects/xgeo/FEEDBACK.md)); refines FB-20 | xgeo | performance | medium | XSH-558 | open on `547ec45a`; 6,500 and 7,100 on XSH `61527fea` |
| FB-42 | `n in [4, 14, 24]` builds the list on every evaluation; a `const` list costs a quarter ([F-05](../projects/xgeo/FEEDBACK.md)) | xgeo | performance | low | — | [XSH #1125](https://github.com/laputa-systems/xsh/pull/1125), consumed in `547ec45a`. The list is no longer built: 8,900 to 6,200 instructions with 12 items |
| FB-43 | An `if` or `??` value inside `collect` costs twice the same choice written as statements ([entry 9](../projects/xarrow/FEEDBACK.md)) | xarrow | performance | medium | — | [XSH #1197](https://github.com/laputa-systems/xsh/pull/1197), consumed in `547ec45a`. 24 to 31% fewer instructions per item: 7,410 to 5,666 for a `let`, 7,207 to 4,989 for a `yield` |
| FB-44 | `.Variant` in a stream block that names its parameter is refused as a stream item; the bare variant works ([reproduction](#a-variant-in-a-block-with-a-parameter)) | xcrdt | diagnostics | low | — | documented: inside a stage block `.name` is always a field of the item (XSH specification 5.5 and 13.1) |
| FB-45 | `==` does not give a list literal the element type of its other operand, so `names == ["a", null]` is a type error for `List[Str?]` ([entry 10](../projects/xarrow/FEEDBACK.md), [entry 13](../projects/xpg/FEEDBACK.md)); related to FB-26 | xarrow, xpg | inference | low | — | open on `547ec45a` |
| FB-46 | A `par-map` worker that uses a captured open socket is told the socket is closed ([entry 12](../projects/xpg/FEEDBACK.md)) | xpg | diagnostics | medium | — | [XSH #1197](https://github.com/laputa-systems/xsh/pull/1197), consumed in `547ec45a`. The message says that the socket belongs to the worker or script that opened it |
| FB-47 | Four more misleading or inconsistent messages: `?` on a call without a Result passes in `let` and fails in `yield`, `cli main stream` ([entries 11 and 12](../projects/xarrow/FEEDBACK.md)), the two field shorthands ([XNATS-9](../projects/xnats/FEEDBACK.md)), and a local module named like a standard one ([F-06](../projects/xgeo/FEEDBACK.md)) | xarrow, xnats, xgeo | diagnostics | low | — | open on `547ec45a` |
| FB-48 | Storing or assigning an `Any` walks everything inside it, so building a value of N nested maps takes N² time: 8,000 levels take 5 s. `json.decode` refuses 1,000 levels | xcrdt | performance | low | — | nested maps are linear with [XSH #1125](https://github.com/laputa-systems/xsh/pull/1125), 8,000 levels in 0.01 s, consumed in `547ec45a`. Nested lists still take 1.35 s for 8,000 levels, because a list value is copied (XSH-225) |
| FB-49 | `let x = {...r, e: .B}` fails with `check.inferred-variant`, although the same expression passes when it is returned | xnats | inference | low | — | documented: an unannotated `let` gives a variant no expected type (XSH specification 5.5) |
| FB-50 | A proc whose last statement calls itself, with no return annotation, passes the checker when a statement calls it and then fails with `compact.indexed-build` | XSH fuzzer | bug | low | — | [XSH #1125](https://github.com/laputa-systems/xsh/pull/1125), consumed in `547ec45a`. The checker reports the open return type at the call |
| FB-51 | [Naming an argument costs 8,000 to 13,000 instructions](#naming-an-argument): `add(a: 1, b: 2)` costs seven times `add(1, 2)` | xarrow, xgrpc | performance | high | XSH-558 | [XSH #1273](https://github.com/laputa-systems/xsh/pull/1273), consumed in `6a1d52c9`. Both cost 1,344 |
| FB-52 | A small function that starts with a guard returning `Err(error.failure(...))`, or that returns a converted number in `Ok`, runs on the scheduler even when the guard does not fire: 11,325 instructions a call against 7,565 | all lanes | performance | medium | XSH-558 | [XSH #1273](https://github.com/laputa-systems/xsh/pull/1273), consumed in `6a1d52c9` |
| FB-53 | Rebuilding a record around a list it only stores reads the whole list again: 1.06 M instructions for 2,000 items | xcrdt | performance | high | XSH-558 | [XSH #1260](https://github.com/laputa-systems/xsh/pull/1260), consumed in `6a1d52c9`. 22,000 for the same list |
| FB-54 | XSH leaves `TCP_NODELAY` off, so the first request on a new TLS connection waits about 40 ms for the peer's delayed acknowledgement: 44.5 ms for a new HTTPS connection on loopback, 2.5 ms with the option set | networking audit | performance | high | — | [XSH #1353](https://github.com/laputa-systems/xsh/pull/1353) sets it on every TCP connection, consumed in `be6de066` |
| FB-55 | [Smolith's HTTP/2 engine gave no way to ask whether data given to a stream had left](../projects/xgrpc/FEEDBACK.md). When a peer lowered its flow-control window after data was queued and then left, XSH reported `Closed` with code 0 although the end of an answer stayed behind | xgrpc | missing primitive in the engine | critical | — | [XSH #1375](https://github.com/laputa-systems/xsh/pull/1375) proves it from its own outgoing frame headers and fails with `NetError.Io` otherwise. A peer that writes raw frames checks 12 endings as server and client, over cleartext and TLS. [Smolith #94](https://github.com/laputa-systems/smolith/pull/94) lets the engine answer; the check in XSH goes once that is released |
| FB-56 | [A store into a list inside a map still walks the map after the map was passed to a function](../projects/xwasm/FEEDBACK.md): about 350 instructions for each entry. FB-30 fixed the store into the outer collection | xwasm | performance | medium | XSH-225 | open on `6a1d52c9` |
| FB-57 | [A record field cannot default to an enum variant](../projects/xwasm/FEEDBACK.md), though a variant is as constant as a number | xwasm | language | low | — | open on `6a1d52c9` |
| FB-58 | [`return if` refuses branches that are calls returning a Result](../projects/xgrpc/FEEDBACK.md), and `fail` takes a constructor but not an error value | xgrpc | language | low | — | open on `6a1d52c9` |
| FB-59 | [JSON numbers above 63 bits cannot be read](../projects/xgrpc/FEEDBACK.md), and no call keeps their text | xgrpc | missing primitive | low | — | open on `6a1d52c9` |
| FB-60 | [A regular expression cannot be matched at an offset, and `Regex.find` keeps every match](../projects/xgrpc/FEEDBACK.md): 856 MB for a million matches in 1 MB of text | xgrpc | missing primitive | medium | — | open on `6a1d52c9` |
| FB-61 | [`Str.parse_float` returns `Infinity` and `NaN`, and `Str.base64_decode` accepts missing padding](../projects/xgrpc/FEEDBACK.md); the contracts of both promise an error | xgrpc | documentation | low | — | open on `6a1d52c9` |
| FB-62 | [A record literal with a short field that a null check narrowed is refused at run time when an optional record is expected](../projects/xgrpc/FEEDBACK.md), although `xsht check` passes. `payload: payload` runs | XSH tests | bug | low | — | open on `6a1d52c9` |
| FB-63 | [Compression works on files only](../projects/xgrpc/FEEDBACK.md): no call takes `Bytes`, and raw DEFLATE and zlib are inflated without a limit on the result. 291 KB of gzip became a file of 300 MB | xgrpc, xcrdt | missing primitive | medium | — | open on `93f6b993`. Blocks compressed gRPC messages and Automerge's saved documents |
| FB-64 | [A handler that returns, behind a statement without a value, is refused at run time](../projects/xpg/FEEDBACK.md), although `xsht check` passes. `let _ =` before the statement avoids it | xpg | bug | low | — | open on `93f6b993` and `5ea434df` |

### Naming an argument

```xsh
pure add(a: Int, b: Int) -> Int { a + b }

cli main(named: Bool, count: Int) {
  var total = 0
  if named { for i in range(count) { total += add(a: i, b: 1) } } else { for i in range(count) { total += add(i, 1) } }
  print $total
}
```

On `547ec45a` the positional loop costs 1,346 instructions an iteration and the named one 9,811
(callgrind, x86_64). `bytes.unpack_le(data, 1, offset: 1)?` costs 17,110 against 4,215 without the name.

### Walking the maps of a returned record

```xsh
type State = {entries: Map[Int, Int], count: Int}
pure same(s: State) -> State { s }

cli main(entries: Int, count: Int) {
  let state = State(entries: {[i]: i for i in range(entries)}, count: 0)
  var total = 0
  for _ in range(count) {
    let next = same(state)
    total += next.count
  }
  print $total
}
```

Each iteration costs about 60,000 instructions with 1,000 entries and 449,000
with 10,000 (callgrind, `fefd5975`, x86_64). A loop that updates a large state
one step at a time is quadratic for that reason alone.

### A variant in a block with a parameter

```xsh
enum Kind { Plain, Fancy }
type Entry = {kind: Kind}
let entries = [Entry(kind: .Plain)]
assert entries[0].kind == .Plain
assert entries |> all { |entry| entry.kind == .Plain }
```

The last line fails with `check.stream-item`: this block names its parameter;
write `entry` instead of `.`.

## Release comparison on Linux arm64 musl

The baseline pair and [release-2c2d92ae](https://github.com/laputa-systems/xsh/releases/tag/release-2c2d92ae5abc81c2e9e00796193e5fa0a4efe237)
both fail the standalone FB-9 and FB-13 checks linked above. Run
`xsht check` separately on each script with an empty XSH_MODULE_PATH
and XSH_PREPARED_CACHE=off. FB-9 reports `compact.indexed-build`.
Rebinding the index before subscripting passes. FB-13 reports
`check.local-inference` with `Build(RecoveryType)` and type mismatches.
On the relocated `ac26242` archive, the later Linux arm64 pair passed
`xsht check .`, `xsht lint .` and all 268 tests with networking disabled
outside loopback. Buildlib verifies the repository pin, so this separate
compatibility result does not qualify a new pin.
This comparison tests released binaries only. Neither result establishes
the behavior of producer head.

For FB-11 save the following as `pair.xsh`.

```xsh
##! Constructor pattern probe.

## Either two integers or one.
export enum Value { Both(Int, Int), Single(Int) }
```

Save this sibling as `variants.xsh` and run `xsht check variants.xsh`.

```xsh
use pair
pure total(v: pair.Value) -> Int {
  match v {
    pair.Both(a, b) => a + b,
    pair.Single(a) => a
  }
}
assert total(pair.Both(1, 2)) == 3
```

Both pairs report `parse.expected-token` at the comma in the pattern.
Moving the enum into the script and removing qualification passes.
Matching just `pair.Single(a)` with an `else` arm also passes.
[XSH #364](https://github.com/laputa-systems/xsh/issues/364) concerned
unqualified imported patterns. Constructor name collisions remain unverified.

## Producer comparison

On XSH `16dc0dd38` the FB-9 verifier asks for an unsigned map key
proof even on a list. FB-13 fails to complete an error-only branch
of a generic Result. Clean Linux arm64 builds fail both probes there
and pass both on [9594d24](https://github.com/laputa-systems/xsh/pull/930).
On macOS arm64, remove the validator binding as described under
[FB-9](../projects/xwasm/FEEDBACK.md#f7--result-arm-loses-the-index-type-during-lowering)
and run `xsht check src/validate.xsh` followed by `xsht test` in xwasm.
The baseline pin fails lowering. The candidate passes all 142 tests.
The released pair now lowers the direct index in both the validator and interpreter.

Use the [corrected FB-13 script](../projects/xgrpc/FEEDBACK.md#f-08--inference-for-a-result-error-conversion). Narrowing both output errors to
MessageError still gives a type mismatch by design. The unconstrained
success constructor uses Error. The original pin already accepts a bare success value with an explicit early error return. The xgrpc helper uses this form and preserves MessageError.

For FB-11 both qualified productions in
[the grammar](https://github.com/laputa-systems/xsh/blob/16dc0dd38f8d2a865b648c254f0ea37e50b0c971/formal/Xsh/Syntax/Grammar/Productions.lean#L3253-L3262)
and [the parser](https://github.com/laputa-systems/xsh/blob/16dc0dd38f8d2a865b648c254f0ea37e50b0c971/src/syntax/parser/pattern.rs#L488) admit one binding.
The owner approved the extension. The #931 candidate at `bfd33d594`
shares the constructor pattern parser and updates both Lean productions.
The pair example now runs. Three bindings still fail arity checking.
The original pin already accepts `.Varint(hi, lo)` with an inferred
variant. The xgrpc decoder uses this form, as recommended by lint.

The owner also approved generic binary conversion work. Testing the
FB-3 candidate against the two wire libraries exposed the same wrong
decimal constant in both the native Protobuf test and its encoder.
The [packed Go golden](../projects/xgrpc/dev/oracle/float_boundary_test.go)
now covers both signs of binary32 overflow.

## Full-width words and byte buffers

The approved FB-1 extension separates 64-bit word operations from the
nonnegative mask methods. [Producer #945](https://github.com/laputa-systems/xsh/pull/945)
rejects shift counts outside 0 through 63. Release `763c36a8` carries it
and [#944](https://github.com/laputa-systems/xsh/pull/944), which borrows
chunks while concatenating bytes. The Wasm interpreter now masks shift
counts at the guest width and stores high-bit memory words directly. A
separate `words.wat` module adds nine WABT assertions, so the 17-assertion
benchmark input stays unchanged. The Protobuf codec builds varints and
ZigZag values from the checked operations and matches all 4,096 Go
`protowire` rows from `fixtures/words.xsh`. The two production files lost
295 lines and gained 54. Neither change touches the range of `UInt` or
decimal parsing. Public unsigned Protobuf values still use two words.
The Wasm interpreter no longer rebuilds a list on each store. It keeps memory in 512-byte chunks and stores in constant time (one step fell from 1,050M to 5.8M instructions at one page).

## Measuring peak RSS

Peak RSS from `/usr/bin/time` includes the binary's file-backed pages.
How many get mapped depends on how much of the file is in the page cache.
A one-line script first measured 12,584 KB on `867789772` and 14,672 KB
on a just-extracted `763c36a8`. After reading both files once, the same
script measured 12,672 to 12,928 KB on the old binary and 12,380 to
12,636 KB on the new one. A local release-equivalent build showed
anonymous RSS of 2,192 KB on the old binary and 2,208 to 2,212 KB on the
new one. Only file-backed RSS moved, with the cache state. Before
comparing runtimes, read each binary once (`cat xsh > /dev/null`) or
compare `RssAnon` from `/proc/self/status`. Do not measure on tmpfs.

## Runtime stats live bytes

On `763c36a8` (Linux x86_64), run `xsht runtime-stats --json s.json q.xsh -- 16384` on the script below. `execution.live_bytes` reports 126 MB. Plain `xsh` keeps RssAnon at 2.6 MB. Replacing the queue with a list of the same items reports 0.

```
let calls = args[0] as Int
var seen = 0
let first: List[Int] = [0]
let queue = first.to_queue()
for r in queue |> par-map(jobs: 10) { |i| f"Hello, n{i}!" } {
  seen += 1
  if seen < calls { queue.push(seen) }
}
print f"seen={seen}"
```

## Call and construction cost

XMCP's stdio server spends about 1.7 million user instructions per `tools/call`, and about 35 of the user-function calls and the record constructions in that path account for most of them. Profiling with `xsht profile` and ablation (see the next two sections) put the cost per operation below. Run `call-cost.xsh` and `callable-cost.xsh` as `perf stat -e instructions:u xsh FILE MODE 100000` minus the same run with count 0, divided by 100000. Linux x86_64, `6c3cd5e9` release and master `e1b8d6867`. The loop alone costs 949 instructions per iteration.

| Mode | 6c3cd5e9 | master |
|------|---------:|-------:|
| `scalar`: `pure f(n: Int) -> Int` | 1,312 | 1,355 |
| `mapped`: `pure f(m: Map[Any]) -> Int` | 9,998 | 11,094 |
| `fallible`: `proc f(n: Int) -> Result[Int]`, called with `?` | 13,198 | 14,718 |
| `held`: the same proc called through a local binding | 16,911 | 19,197 |
| `record`: three fields | 12,345 | 14,029 |
| `five`: five fields | 18,782 | 21,090 |
| `five_defaulted`: five fields, three given, `d: Map[Any] = {}` and `e: Int = 0` defaulted | 29,430 | 34,059 |
| `callable-cost.xsh named` | 15,859 | 18,303 |
| `callable-cost.xsh field`: `let handler = tool.handler` then `handler(call)` | 29,730 | 37,090 |

On `fefd5975` ([XSH #982](https://github.com/laputa-systems/xsh/pull/982)) the same script, counted by Valgrind's callgrind on a VM without hardware counters, 20,000 calls minus none:

| Mode | 915295bf | fefd5975 | Scalar calls |
|------|---------:|---------:|-------------:|
| `scalar` | 1,312 | 1,300 | 1.0 |
| `mapped` | 10,310 | 7,272 | 5.6 |
| `fallible` | 13,510 | 11,681 | 9.0 |
| `held` | 17,815 | 14,943 | 11.5 |
| `record` | 12,640 | 6,235 | 4.8 |
| `five` | 19,078 | 8,331 | 6.4 |
| `five_defaulted` | 34,166 | 12,722 | 9.8 |
| `callable-cost.xsh named` | 16,467 | 15,227 | 11.7 |
| `callable-cost.xsh field` | 30,930 | 21,086 | 16.2 |

On `547ec45a` ([XSH #1020](https://github.com/laputa-systems/xsh/pull/1020), [#1125](https://github.com/laputa-systems/xsh/pull/1125) and [#1197](https://github.com/laputa-systems/xsh/pull/1197)), counted the same way:

| Mode | fefd5975 | 547ec45a | Scalar calls |
|------|---------:|---------:|-------------:|
| `scalar` | 1,301 | 1,336 | 1.0 |
| `mapped` | 7,272 | 5,378 | 4.0 |
| `fallible` | 11,681 | 7,008 | 5.2 |
| `held` | 14,943 | 12,646 | 9.5 |
| `record` | 6,235 | 6,179 | 4.6 |
| `five` | 8,331 | 8,250 | 6.2 |
| `five_defaulted` | 12,722 | 12,095 | 9.1 |
| `callable-cost.xsh named` | 15,227 | 9,305 | 7.0 |
| `callable-cost.xsh field` | 21,086 | 19,507 | 14.6 |

Callgrind agrees with the `perf` column above to 0.1% for `scalar` and within 5% for most modes. Compare its counts only with each other.

On the older releases any signature outside the scalar plan costs ten times the scalar call. A perf profile of the `mapped` loop shows memcpy, `FullFunctionView::header`, `LoweredValue` drop and clone, `resolve_active_call` and `finish_call_with_cleanup_contexts` as the largest self-time symbols. XMCP cut 24% of its per-call instructions (1,715,500 to 1,304,300) by calling fewer functions on the request path, not by doing less work. Proposed contract: a call and a record construction whose arguments are shared containers should cost within a small factor of a scalar call.

```xsh
## Cost of one call, by kind. Usage: call-cost.xsh MODE COUNT
type Three = {a: Int, b: Str, c: Map[Any]}
type Five = {a: Int, b: Str, c: Map[Any], d: Map[Any], e: Int}
type FiveDefaulted = {a: Int, b: Str, c: Map[Any], d: Map[Any] = {}, e: Int = 0}
pure scalar(n: Int) -> Int { n + 1 }
pure mapped(m: Map[Any]) -> Int { 1 }
proc fallible(n: Int) -> Result[Int] { Ok(n + 1) }
proc task(n: Int) -> Result[Int] { Ok(n + 1) }

proc main(...argv: List[Str]) [io, error] {
  let mode = argv[0]
  let count = argv[1].parse_int()?
  let m: Map[Any] = {a: 1}
  let held = task
  var total = 0
  if mode == "loop" { for index in range(count) { total += 1 } }
  if mode == "scalar" { for index in range(count) { total += scalar(index) } }
  if mode == "mapped" { for index in range(count) { total += mapped(m) } }
  if mode == "fallible" { for index in range(count) { total += fallible(index)? } }
  if mode == "held" { for index in range(count) { total += held(index)? } }
  if mode == "record" { for index in range(count) { total += Three(a: index, b: "x", c: m).a } }
  if mode == "five" { for index in range(count) { total += Five(a: index, b: "x", c: m, d: m, e: 1).a } }
  if mode == "five_defaulted" { for index in range(count) { total += FiveDefaulted(a: index, b: "x", c: m).a } }
  print f"{mode} {total}"
}
```

```xsh
## A proc called by name against the same proc called through a record field.
## Usage: callable-cost.xsh MODE COUNT
type Call = {method: Str, name: Str, args: Map[Any]}
type Handler = proc(call: Call) [fs, net, process, env, time, error, io] -> Result[Map[Any], Error]
type Tool = {name: Str, handler: Handler}

proc greet(call: Call) -> Result[Map[Any], Error] {
  Ok({text: call.name})
}

proc main(...argv: List[Str]) [fs, net, process, env, time, error, io] {
  let mode = argv[0]
  let count = argv[1].parse_int()?
  let call = Call(method: "tools/call", name: "greet", args: {})
  let tool = Tool(name: "greet", handler: greet)
  var total = 0
  if mode == "named" { for index in range(count) { total += greet(call)?.len() } }
  if mode == "field" {
    for index in range(count) {
      let handler = tool.handler
      total += handler(call)?.len()
    }
  }
  print f"{mode} {total}"
}
```

## Optional proc field in a nested if-let

`xsht check` passes this script on `6c3cd5e9` and on master `e1b8d6867`. Running it fails with `compact.indexed-build: indexed IR could not encode \`full_ir_verification\`: ground producer parameter disagrees with its signature`. Binding the field first (`let found = registry.server.watch`, then `if let watch = found`) makes it run, and so does removing the `offered: Map[Any]` field. XMCP hit it in `mcp/dispatch.xsh` at `if let watch = registry.server.watch` and kept the two-step binding.

```xsh
type Watcher = proc(since: Str) [error] -> Result[Int, Error]
type Server = {watch: Watcher?}
type Registry = {server: Server, offered: Map[Any]}

proc listen(registry: Registry, watch: Watcher) -> Result[Int] { Ok(1) }

proc route(registry: Registry) -> Result[Int] {
  if let watch = registry.server.watch { return listen(registry, watch) }
  Ok(0)
}

proc tick(since: Str) -> Result[Int, Error] { Ok(7) }

proc main() [error] {
  let registry = Registry(server: Server(watch: tick), offered: {})
  print f"{route(registry)?}"
}
```

## Profiling a queue-fed par-map

`xsht profile --quiet fixtures/bench.xsh < requests.jsonl` on the XMCP stdio server reports only the main-thread loop (`serve`, `method:push`, `method:remove`). Every function that `perform` runs inside the queue-fed `par-map` is absent, although the profile header lists "fused par-map/reduce workers" as unobserved. A server whose work happens in a work list cannot be profiled by function. XMCP profiled a copy of its server that drains the queue sequentially instead.

## Reading a hex digest

Dependency hashes and lock files carry digests as hex text. The best form found reads four bytes at a time through `Int`. On `fefd5975`, x86_64, one 32-byte digest took 24 us this way, 96 us digit by digit and 1 us through `base64_decode`. Using it cut one xcrdt replay from 4.4 s to 3.1 s.

```xsh
pure unhex(text: Str) -> Result[Bytes, Error] {
  return Err(error.failure("invalid hex")) unless rx"\A(?:[0-9a-f]{8})*\z".matches(text)
  Ok(bytes.concat([bytes.pack_be(f"0x{text.byte_slice(i * 8, 8)}" as Int, 4)? for i in range(text.byte_len() / 8)]))
}
```

`xsht api search:hex` lists only the encoder.

## Record literals that lose the expected type

```xsh
type Edit = {value: Str?}
let edit = Edit(value: null)
let flat = [edit, {...edit, value: "v"}]        # accepted
let nested = [[edit], [{...edit, value: "v"}]]  # expected List[Record], found List[Record]

type State = {names: Map[Int], order: List[Int]}
let state = State(names: {a: 1}, order: [1])
let list = [state, {...state, order: []}]       # accepted
let map = [state, {...state, names: {}}]        # expected names: Map[Int], found names: Record
```

Annotating the binding accepts the last one.

## Storing after a call

An in-place store into a `Map` or `List` local takes constant time, and so does passing it to a pure function. Alternating the two makes each store take time proportional to the whole collection, without extra allocation: 724 us against 1 us for 1,000 entries of 64 numbers on `fefd5975`, x86_64.

```xsh
pure peek(m: Map[Int, List[Int]]) -> Int { m[0][0] }

pure work(entries: Int, count: Int) -> Int {
  let row = [0 for _ in range(64)]
  var m: Map[Int, List[Int]] = {[i]: row for i in range(entries)}
  var total = 0
  for i in range(count) {
    total += peek(m)
    m[0][1] = i
  }
  total
}
print f"{work(1000, 100)}"
```

Building a record has the same cost. `Box(blocks: box.blocks, count: box.count + 1)` walks the unchanged `blocks` list on every step: 30,000 instructions with 10 elements and 1,280,000 with 1,000. The runtime remembers that one shared value matched a parameter's type, but not the shared values inside it, so any new outer value is checked in full.

## Lists the verifier refuses

```xsh
type Item = {tags: List[Int], n: Int}
type Box = {items: List[Item]}
pure make(ns: List[Int]) -> Box { Box(items: [{tags: [], n: n} for n in ns]) }
print make([1]).items.len()
```

`xsht check` reports `compact.indexed-build`: "ground match expression has no subject contract". `tags: [0]` or `Item(...)` in place of the literal passes. This one reports "ground list producer has no item contract":

```xsh
enum Side { Left, Right }
pure side(value: Side, m: Map[Int]) -> Int {
  match value {
    Left => return m.len()
    Right => return 0 - m.len()
  }
}
proc main() -> Result[Any] {
  [1, 2]
}
```

## Producer review order

1. Prioritize FB-1 through FB-5 together. On the original Darwin arm64 pair
   run `xsht api method:Int.bit_and`, `xsht api api:bytes.pack_le`,
   `xsht api search:pack_float` and `xsht api method:Str.parse_uint`.
   Nonnegative masks work. The float lookup returns only unpacking.
   In a checked script, both endian packers reject −1 for widths 1, 2,
   4 and 8. Unpack an all-FF buffer at those widths to obtain 255, 65535,
   4294967295 and −1. `let small: UInt = 7` succeeds while
   `"18446744073709551615".parse_uint()` returns Err. Use the signed
   Arrow columns, Protobuf field vectors and Wasm linear memory as
   correctness workloads before comparing implementations. H3 cell IDs
   fit signed Int. Its digit loop exercises shifts, not the u64 ceiling.
3. Keep FB-6 and FB-7 separate from numeric work. Require bounded queues, cancellation and
   per-connection write progress for xnats. Verify gRPC trailers and
   independent stream cancellation over one connection before claiming RPC.
   For FB-8, `xsht api search:tls` lists server acceptance and HTTP
   facilities. The raw client upgrade and PBKDF2 probes remain unresolved.
   Review the tooling and docs for FB-12 and FB-14.

## Recording rules

- Expected vs observed behavior, minimal standalone XSH repro, exact
  release/platform, measured evidence, proposed generic contract.
- Classification: bug / semantic limitation / performance / missing generic
  facility / tooling. No issue from a guess.
- A fix is consumed only from a qualified release; then re-run every
  affected lane and record before/after evidence here.
- No permanent downstream workaround: temporary test-only probes must be
  isolated and removed once the producer fix lands.

## Consumption log

| Date | Release | Findings affected | Result |
|------|---------|------------------|--------|
| 2026-12-20 | `release-8a71ca7db861e02176a6e5151621bd10395ed588` (baseline) | all | baseline |
| 2026-12-20 | [`7c95adff2`](https://github.com/laputa-systems/xsh/releases/tag/release-7c95adff24bae1f83d050945f2c0d57d4fd6b5cb) | FB-9, FB-11, FB-13 | The same three scripts changed from lowering, parser and inference errors to successful checks and execution on macOS arm64 and isolated Linux arm64 musl. Removed two Wasm index bindings. The Protobuf simplifications already worked on the original release. |
| 2026-12-20 | [`867789772`](https://github.com/laputa-systems/xsh/releases/tag/release-86778977246051d75c35a54dab6cb31d05d2d0c3) | FB-2, FB-3 | Arrow and Protobuf use native float packing. Arrow and PostgreSQL use signed fields. Wasm preserves raw binary64 words, including negative NaN payloads. All 429 tests, 12 native checks, 17 qualification checks and the performance profile passed on macOS arm64. The isolated Linux arm64 run covered the native checks and tests. |
| 2026-12-21 | [`763c36a8`](https://github.com/laputa-systems/xsh/releases/tag/release-763c36a8c006d6b7c52d57a63076a31ebd8ccd4c) | FB-1, FB-5 | Wasm and Protobuf use the checked word operations. On Threadripper Alpine x86_64 all 429 tests, 12 native checks, the WABT oracle and the Go word comparison passed. The Python and protoc reference profile still needs Linux inputs. An apparent startup RSS rise was withdrawn as a page-cache artifact (FB-15). |
| 2026-12-21 | [`6c3cd5e9`](https://github.com/laputa-systems/xsh/releases/tag/release-6c3cd5e98272001908f5612e24573e5320658af4) | FB-17 | Carries XSH #958 (FB-17, XSH-551) and #959 (par-map workers stay between stages). On Threadripper Alpine x86_64 all 435 tests and 12 native checks passed. |
| 2026-12-21 | [`79e4386f`](https://github.com/laputa-systems/xsh/releases/tag/release-79e4386f9036c3417292ff7bb6c1468a4959b654) | FB-19 | Carries XSH #968 (`Float.acos`, `asin`, `atan`) and #969 (one ulp of native inverse trigonometric rounding allowed). xgeo replaced the `atan2` identity with `acos` and `atan` and dropped the excused row: on Threadripper Alpine x86_64 the H3 comparison matches 27,152 of 27,152 at resolutions 0-15, with all 435 tests and 12 native checks passing. |
| 2026-12-21 | [`915295bf`](https://github.com/laputa-systems/xsh/releases/tag/release-915295bfe7c75b60eeab35b65f396ce2c59b8791) | none | Carries XSH #970 (the `par-map` environment snapshot is shared between items), the stdio call-cost work behind FB-20 to FB-22, which stay open. [XMCP #13](https://github.com/laputa-systems/xmcp/pull/13) counted 7.4% fewer user instructions per stdio `tools/call` against `6c3cd5e9`, 1,303,700 to 1,207,700. All 435 tests and 12 native checks passed on Threadripper Alpine x86_64 and hosted macOS arm64, Linux x86_64 and Linux arm64. All eight external comparisons passed on Linux x86_64. |
| 2026-12-22 | [`fefd5975`](https://github.com/laputa-systems/xsh/releases/tag/release-fefd597571d17aa6b399dda961c5e9b18d4ad4ab) | FB-20, FB-21, FB-22, FB-24 | Carries XSH #982 and the queue-fed `par-map` profiler fix. All 435 tests, 12 native checks and 17 qualification checks passed on Linux x86_64. Instructions fell 5 to 15% on the codec workloads and 14.4% per XMCP stdio call ([XMCP #14](https://github.com/laputa-systems/xmcp/pull/14)), on unchanged sources ([paired comparison](../README.md#effect-of-xsh-982)). |
| 2026-12-23 | [`547ec45a`](https://github.com/laputa-systems/xsh/releases/tag/release-547ec45af98d0bb3c66563b7d1bc0f740ea268ff) | FB-20 to FB-23, FB-28 to FB-38, FB-40, FB-42, FB-43, FB-46, FB-48, FB-50 | Carries XSH #1020, #1031, #1042, #1125 and #1197. On Linux x86_64 all 672 tests and all eight external comparisons passed. Instructions fell 4 to 19% on 15 of 18 workloads, stayed level on XMCP dispatch and rose 1% on the H3 grid, on unchanged sources ([paired comparison](../README.md#effect-of-xsh-1125-and-1197)). The recorded reproductions of FB-25, FB-26, FB-27, FB-36, FB-45 and FB-47 still fail as described. |
| 2026-12-23 | [`6a1d52c9`](https://github.com/laputa-systems/xsh/releases/tag/release-6a1d52c90ba87f6150ca07b462de6bd4a158458a) | FB-51, FB-52, FB-53 | Carries XSH #1260 and #1273. On Linux x86_64 all 672 tests and all eight external comparisons passed. Instructions fell 12 to 19% on Arrow encoding and the Wasm interpreter, 2 to 3% on four workloads and moved under 1% on the rest, on unchanged sources ([paired comparison](../README.md#effect-of-xsh-1260-and-1273)). |
| 2026-12-24 | [`be6de066`](https://github.com/laputa-systems/xsh/releases/tag/release-be6de06694f173768f54a60d178e327a070ff3aa) | FB-6, FB-7, FB-8, FB-54, FB-55 | Carries XSH #1353 and #1375, the networking calls that xnats, xpg and xgrpc now use. |
| 2026-12-25 | [`93f6b993`](https://github.com/laputa-systems/xsh/releases/tag/release-93f6b993363e156332401516cb284a055220232c) | none | Uses Smolith 0.4.0, so a peer that sends HTTP/2 pings and never reads can no longer end the process (XSH-627). On Linux x86_64 all 698 tests and the native checks passed on unchanged sources. |
