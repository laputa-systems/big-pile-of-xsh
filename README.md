# big-pile-of-xsh

A monorepo of ambitious native XSH implementations, built to find and fix deficiencies in XSH through real interoperability, conformance and performance evidence.

Start with [the roadmap](docs/roadmap.md). Eight independent lanes: xnats (NATS), xarrow (Arrow), xgrpc (gRPC/Protobuf), xpg (PostgreSQL client), xwasm (WebAssembly toolkit and reference interpreter), xcrdt (Automerge), xical (iCalendar), xgeo (H3).

## Run the native gates

From the repository root, `dev/check` acquires the locked tools, verifies
their digests with sha256sum and runs Buildlib. Use `dev/check xpg` for one lane. The
full profile runs static checking, lint and all eight
nonempty suites. Each lane freezes discovered test IDs and rejects an
empty selection. Hosted CI uses `make test` to run this profile on
macOS arm64 with sandbox-exec and on both Linux architectures with
Docker and a pinned Alpine image. The tests can use loopback only.

For offline runs after acquisition, retain the directory reported by
`dev/acquire`. From the root, set PATH to include it first, clear
XSH_MODULE_PATH and set XSH_PREPARED_CACHE=off, then run
`xsh "$bin/buildlib/buildlib.xsh" check dev --json` with bin set to that
directory. A direct `xsht test` also discovers all eight test roots.

## External qualification

Run `dev/check qualification` manually on macOS arm64 or Linux. The eight
`oracle-<lane>` profiles can also run independently, for example
`dev/check oracle-xpg`. Each runs its native suite before the reference.
A failed prerequisite fails that run. The default profile stays offline
after acquisition and excludes these comparisons.

The [launcher](dev/oracle) uses the lane locks, fresh scratch directories
and loopback servers. It keeps each verified download in `.work/oracle`
under its SHA-256 and uses Go modules with checked-in checksums, so only the
first run needs a network. `dev/oracle acquire xpg` stops after one lane's
downloads. Use a non-root account with Go
1.27.5, Node 26.14, Python 3.14.11, uv, jaq, curl, sha256sum,
unzip, tar, CMake, Ninja, Make, Bison 3.8, Flex and a C/C++ toolchain.

The locks name the NATS server digest, PyArrow wheel and protoc archive for
each target, and a host without an entry fails with an error that names it.

- **macOS arm64:** with Homebrew, prepend `/opt/homebrew/opt/bison/bin` to PATH.
- **Linux:** use a glibc host, because the reference tools are glibc builds. The
  XSH under test stays the static musl release. It also needs `musl-gcc` (Ubuntu `musl-tools`): H3 is built
  against musl so that both sides use the
  [same libm](projects/xgeo/PARITY.md#the-reference-libm).

The launcher builds the NATS server and checks its digest. The
[oracles workflow](.github/workflows/oracles.yml) runs all eight comparisons on Linux
x86_64 and arm64 and on macOS arm64 when a reference or a tool pin changes.

## Performance

Run `dev/check performance` for five trials at two sizes of H3
decoding and three sizes of Arrow, Protobuf and PostgreSQL wire conversion
and Wasm module re-encoding, the lane workloads below and the
[XMCP workloads](#xmcp-workloads). Use
`dev/bench /absolute/path/to/runner` to alternate the locked interpreter with
another executable accepting the same script and arguments. `--only codecs`,
`--only lanes` or `--only xmcp` before the runner selects one part. Every trial checks the full output digest.
Divide rows by elapsed seconds for throughput. CPU and peak RSS include
startup and output. Short runs can fall below the timer resolution.
`python3.14 dev/encode_reference.py xarrow 1` prints 64 independent wire rows.
Bare invocation shows help and `--version` identifies the source by digest.
Where `perf` can count, each workload also reports retired user-space
instructions per runner, including child processes.

The [NATS benchmark](projects/xnats/PARITY.md) measures an idle broker
and verified message bursts. The codec benchmarks use `jaq` to report allocation counts
and bytes by phase from a separate, output-checked `xsht runtime-stats`
run on the pinned interpreter. Its timing is excluded. The optional
runner and NATS benchmark report no allocation counts.

### Lane workloads

[`dev/workloads`](dev/workloads) lists two sizes of one representative job per lane, with
the digest of its output. `dev/oracle LANE` takes each digest from the reference again.

| Lane | Work | Expected output from |
| --- | --- | --- |
| Arrow | Encode a seven-column table, decode it, sum it and a slice | Python integers |
| CRDT | Edit a list on three replicas, deliver every change backwards | Python list |
| H3 | Rings within three steps of each cell | H3 C library |
| iCalendar | Read a zone, expand daily, weekly and monthly rules in it | Python `zoneinfo` |
| NATS | Parse PUB frames, route them to plain and queue subscribers, frame the MSGs | Python |
| Wasm | Store, copy and sum 64-bit words, some across a word boundary | WABT `wasm-interp` |

Protobuf and PostgreSQL have the codec workloads only. A gRPC call needs a peer and a PostgreSQL
report a server, so neither gives a digest that one process can reproduce.

### XMCP workloads

[XMCP](https://github.com/laputa-systems/xmcp) stays in its own repository.
`sources.lock.json` pins commit `4c6e6bea` by archive SHA-256 and size, with the
XSH release `93f6b993` its own lock must name. `dev/acquire-xmcp` downloads that
archive once into `.work/xmcp`, then verifies and extracts it offline.
`dev/bench` puts the tree on the module path and runs three scripts from
[dev/xmcp](dev/xmcp):

- `dispatch.xsh` decodes, dispatches and encodes `tools/call` requests in
  process against a server with 1 or 31 tools, at 512 and 4,096 calls.
- `stdio.xsh` is an XSH client that starts XMCP's own `fixtures/bench.xsh` and
  makes 64 or 512 calls one at a time. CPU and instructions cover both
  processes. `runtime-stats` reports the client and the server apart.

The runner under test runs both ends and is passed as `BENCH_RUNNER`. Each
trial's output, every reply or reply text, must match a digest that `awk`
computes from the call count alone.

Paired run on Threadripper (Alpine x86_64), five alternating pairs per
workload, load average 1.3 to 1.7 (a quiet host), at XMCP `8ea07d16`. The old
runner is `763c36a8` and the new one `6c3cd5e9`, which carries
[XSH #959](https://github.com/laputa-systems/xsh/pull/959) (`par-map` worker
threads kept between stages). `/usr/bin/time` reports CPU in 10 ms steps, so
only instruction counts, page faults and allocations resolve differences here.
Outputs matched on both. Allocations come from the pinned interpreter only.

| Workload | Instructions, M, old → new | CPU pair ratio | Minor page faults, old → new | Execution allocations | Allocated MB |
|---|---:|---:|---:|---:|---:|
| dispatch, 1 tool, 4,096 calls | 4,708.3 → 4,708.5 | 1.00 | 6,886 → 6,865 | 2,396,751 | 322.5 |
| dispatch, 31 tools, 4,096 calls | 4,807.5 → 4,807.7 | 1.00 | 6,865 → 6,883 | 2,410,276 | 323.5 |
| stdio, 64 calls | 1,494.4 → 1,488.9 | 1.05 | 19,285 → 18,365 | 27,457 server | 3.8 server |
| stdio, 512 calls | 2,692.6 → 2,648.6 | 0.98 | 25,095 → 18,386 | 248,982 client, 173,981 server | 33.0 client, 22.8 server |

In-process dispatch is unchanged, as it should be: it starts no `par-map`
stage. The stdio server runs one stage per call (513 for 512 calls), and #959
removes the thread each stage started. Between the two sizes a stdio call costs
2.68 million instructions on `763c36a8` and 2.59 million on `6c3cd5e9` (-3.2%),
and 13.0 minor page faults on `763c36a8` against 0.05 on `6c3cd5e9`. XMCP's own
benchmark, which samples the server's CPU time directly, puts the CPU saving at
31% per call
([qualification](https://github.com/laputa-systems/xmcp/blob/main/docs/qualification.md)).
Between sizes, one in-process call costs about 1.03 million instructions and
580 allocations.

The earlier pair, `86778977` against `763c36a8` at XMCP `4ecb45c8`, differed
by under 0.2% in instructions, so #944 and #945 do not move these XMCP paths.

### Effect of newer XMCP sources

The benchmark source moved from `8ea07d16` to `88ad74fb`, which cuts XMCP's own
request path ([XMCP #11](https://github.com/laputa-systems/xmcp/pull/11)). Both
sources ran on the same `fefd5975` runtime, so the runtime is not part of the
difference. Every reply matched the same digest. Instructions come from callgrind
and cover both processes for stdio.

| Workload | Instructions, M | Execution allocations | Allocated MB |
|---|---:|---:|---:|
| dispatch, 1 tool, 4,096 calls | 4,420.3 → 2,992.6 (-32%) | 1,889,293 → 1,470,176 | 253.4 → 191.8 |
| dispatch, 31 tools, 4,096 calls | 4,528.0 → 3,092.3 (-32%) | 1,907,851 → 1,488,734 | 255.9 → 194.3 |
| stdio, 64 calls | 1,742.2 → 1,657.1 (-5%) | server 16,754 → 16,290 | server 3.1 → 3.0 |
| stdio, 512 calls | 2,923.4 → 2,588.0 (-11%) | server 88,462 → 84,862 | server 16.7 → 15.7 |

Between the two sizes, an in-process call falls from 957,000 to 608,000
instructions (-36%) and a stdio call from 2.64 to 2.08 million (-21%). CPU time was
not compared because the machine was busy.

### Effect of XSH #1260 and #1273

Release `6a1d52c9` makes a named argument cost what a positional one does and runs small
functions that guard, convert or build a `Result` in one step
([XSH #1273](https://github.com/laputa-systems/xsh/pull/1273)), and rebuilds a record
without reading the lists it only stores
([XSH #1260](https://github.com/laputa-systems/xsh/pull/1260)). The same sources ran on
`547ec45a` and `6a1d52c9` on a 4-core x86_64 cloud VM, and every output matched.
Instructions come from callgrind, CPU from five alternating pairs of `dev/bench`.

| Workload | Instructions, M | CPU pair ratio |
|---|---:|---:|
| Arrow, 8,192 pairs | 365.6 → 294.5 (-19%) | 0.86 (0.80 to 1.00) |
| Wasm interpreter, 4,096 words | 20,613 → 18,149 (-12%) | 0.92 (0.83 to 0.95) |
| Arrow table, 16,384 rows | 7,663 → 7,416 (-3%) | 0.96 (0.71 to 1.07) |
| Automerge replay, 128 edits | 12,947 → 12,665 (-2%) | 0.99 (0.82 to 1.19) |
| Protobuf, 8,192 pairs | 2,693 → 2,641 (-2%) | 0.84 (0.74 to 1.13) |
| NATS routing, 4,096 frames | 3,501 → 3,436 (-2%) | 0.94 (0.65 to 0.98) |
| PostgreSQL, 8,192 rows | 985.4 → 985.3 (0%) | 0.86 (0.77 to 1.20) |
| Wasm, 128 modules | 3,392 → 3,385 (0%) | 1.20 (0.89 to 1.30) |
| iCalendar, 2,176 occurrences | 7,655 → 7,647 (0%) | 0.86 (0.85 to 1.03) |
| H3 grid, 1,920 cells | 13,995 → 13,992 (0%) | 0.90 (0.85 to 1.38) |
| H3, 3,968 IDs | 541.0 → 539.3 (0%) | 1.00 (0.60 to 1.25) |
| XMCP dispatch, 512 calls | 813.1 → 816.8 (0%) | 1.07 (1.00 to 1.13) |

CPU time was noisy: only the Wasm interpreter and NATS rows have a range wholly below 1.00.

### Effect of XSH #1125 and #1197

Release `547ec45a` changes a collection in place where it was copied, converts a number
from bytes without the scheduler ([XSH #1125](https://github.com/laputa-systems/xsh/pull/1125)),
and runs small functions and loops over inferred parameters in one step
([XSH #1197](https://github.com/laputa-systems/xsh/pull/1197)). The same sources ran on
`fefd5975` and `547ec45a` on a 4-core x86_64 cloud VM, and every output matched.
Instructions come from Valgrind's callgrind. CPU is the median ratio of five alternating
pairs of `dev/bench` with nothing else running, with its range.

| Workload | Instructions, M | CPU pair ratio |
|---|---:|---:|
| Arrow table, 16,384 rows | 8,798 → 7,663 (-13%) | 0.87 (0.82 to 0.89) |
| Arrow, 8,192 pairs | 430.2 → 365.6 (-15%) | 0.75 (0.50 to 1.00) |
| Automerge replay, 128 edits | 14,407 → 12,947 (-10%) | 0.90 (0.87 to 1.14) |
| Protobuf, 8,192 pairs | 2,832 → 2,693 (-5%) | 0.95 (0.95 to 1.05) |
| PostgreSQL, 8,192 rows | 1,150 → 985.4 (-14%) | 0.80 (0.78 to 0.88) |
| Wasm interpreter, 4,096 words | 23,432 → 20,613 (-12%) | 0.91 (0.73 to 0.98) |
| Wasm, 128 modules | 4,164 → 3,392 (-19%) | 0.79 (0.76 to 0.87) |
| iCalendar, 2,176 occurrences | 8,200 → 7,655 (-7%) | 0.86 (0.84 to 1.02) |
| NATS routing, 4,096 frames | 3,701 → 3,501 (-5%) | 1.00 (0.81 to 1.14) |
| H3 grid, 1,920 cells | 13,887 → 13,995 (+1%) | 1.01 (0.89 to 1.39) |
| H3, 3,968 IDs | 561.4 → 541.0 (-4%) | 1.00 (0.71 to 1.17) |
| XMCP dispatch, 512 calls | 815.4 → 813.4 (0%) | 1.00 (0.92 to 1.08) |

Only the Arrow table, PostgreSQL and both Wasm rows have a CPU range wholly below 1.00, so
only those CPU gains are claimed. Execution allocations of the codecs fell from 352,802 to
221,766 for Arrow, 1,335,923 to 1,139,406 for Protobuf, 636,557 to 431,918 for PostgreSQL
and 1,305,809 to 1,164,547 for Wasm. Peak RSS rose by 1 to 2 MB on every workload.

### Effect of XSH #982

Release `fefd5975` prepares call targets, arguments, defaults and type contracts
once per call site and builds records in place
([XSH #982](https://github.com/laputa-systems/xsh/pull/982)). The same sources ran
on `915295bf` and `fefd5975` on a 4-core x86_64 cloud VM with nothing else running,
and every output matched. The VM has no hardware counters, so instructions come from
Valgrind's callgrind. CPU is the median ratio of five alternating pairs, with its
range. Allocations come from `xsht runtime-stats`.

| Workload | Instructions, M | CPU pair ratio | Execution allocations | Allocated MB |
|---|---:|---:|---:|---:|
| Arrow, 8,192 pairs | 450.3 → 428.4 (-5%) | 0.83 (0.80 to 1.00) | 352,796 → 352,802 | 26.3 → 26.3 |
| Protobuf, 8,192 pairs | 3,327.9 → 2,831.4 (-15%) | 0.82 (0.71 to 0.93) | 1,417,827 → 1,335,923 | 295.9 → 277.1 |
| PostgreSQL, 8,192 rows | 1,194.8 → 1,133.5 (-5%) | 0.75 (0.65 to 1.09) | 636,548 → 636,557 | 140.5 → 140.5 |
| Wasm, 128 modules | 4,472.5 → 3,902.3 (-13%) | 0.85 (0.79 to 1.23) | 1,365,863 → 1,305,809 | 393.2 → 371.3 |
| H3, 3,968 IDs | 639.9 → 564.1 (-12%) | 0.67 (0.60 to 1.14) | 157,660 → 131,222 | 23.7 → 19.9 |
| H3, 103,168 IDs | not counted | 0.65 (0.48 to 0.84) | not counted | not counted |
| XMCP dispatch, 512 calls | 1,085.7 → 991.6 (-9%) | 0.83 (0.66 to 0.92) | not counted | not counted |
| XMCP stdio, 512 calls | not counted | 0.93 (0.89 to 1.01) | not counted | not counted |

The instruction counts decide the result. Several CPU ranges cross 1.00, and short
runs are near the 10 ms timer step, so the larger CPU drops are not claimed.

### Effect of XSH #932

The [qualified release](https://github.com/laputa-systems/xsh/releases/tag/release-86778977246051d75c35a54dab6cb31d05d2d0c3)
replaces handwritten signed fields and floating-point encoders. The
[paired measurements](https://github.com/laputa-systems/big-pile-of-xsh/commit/7e765b7)
use that same runtime for both versions. The Wasm comparison also removes
per-byte concatenation. All outputs matched Python or WABT.

| Workload | Median CPU seconds, before → after | Execution bytes allocated, MB | Peak RSS, MB |
|---|---:|---:|---:|
| Arrow, 8,192 pairs | 0.81 → 0.02 | 96.2 → 26.9 | 22.9 → 22.2 |
| Protobuf, 8,192 pairs | 0.27 → 0.15 | 532.7 → 326.5 | 24.6 → 24.2 |
| PostgreSQL, 8,192 rows | 0.09 → 0.05 | 169.4 → 140.4 | 25.0 → 25.0 |
| Wasm, 128 modules | 0.39 → 0.20 | 566.8 → 395.1 | 30.8 → 30.7 |

### Effect of XSH #944 and #945

Release `763c36a8` borrows byte chunks during concatenation (#944) and
adds checked word operations (#945). Two paired series on Threadripper
(Alpine x86_64) separate the runtime from the consumer change. Each ran
`fixtures/encode.xsh` at inputs 1, 8 and 128 in five alternating pairs
under `perf stat`, with matching output checked on every pair, plus one
`/usr/bin/time` run and one `xsht runtime-stats` run per side. The host
was busy, so CPU time decides only effects above 10%. Instructions,
allocations and RSS do not depend on load. Rows below use input 128.

The runtime series runs the `867789772` and `763c36a8` xsh on the same
sources:

| Workload | Execution allocations | Allocated MB | Retired instructions, M |
|---|---:|---:|---:|
| Arrow | 368,882 → 352,498 | 26.9 → 26.2 | 440.7 → 438.3 |
| Protobuf | 1,450,288 → 1,401,136 | 326.5 → 324.7 | 2,694.7 → 2,687.5 |
| PostgreSQL | 636,250 → 636,250 | 140.4 → 140.4 | 910.6 → 910.6 |
| Wasm | 1,422,397 → 1,365,565 | 394.9 → 393.1 | 3,366.4 → 3,363.4 |

Concatenation removed 3 to 4% of allocations. Median CPU pair ratios
stayed between 0.98 and 1.01. Peak RSS is omitted. The new binary had just
been extracted, so its file pages were all cached and the kernel mapped
more of them, which added about 2 MB of file-backed RSS. Anonymous memory
is unchanged. Read the binaries once before measuring RSS (FB-15).

The consumer series runs the `763c36a8` xsh on the sources before and
after the word migration. Protobuf allocated bytes fell from 324.7 to
295.9 MB while allocations rose from 1,401,136 to 1,417,529, retired
instructions from 2,687.5 to 2,718.0 million and the tracked peak from
488.5 to 489.6 KB. Its median CPU pair ratio was 1.02. The Wasm benchmark
module has no word instructions and did not change. Arrow and PostgreSQL
sources did not change.

Five alternating pairs on macOS arm64 include startup and output. Wasm
ran on a busy host. Its paired CPU ratios ranged from 1.86 to 2.11.
The timer reports hundredths of a second. Allocation traffic sums all
requests during execution and can far exceed peak memory.

## Independent checks

These are bounded comparisons. Each lane's parity ledger records its gaps.
Foreign tools stay outside the production import path.

| Lane | Native tests | Comparison |
|---|---:|---|
| [xnats](projects/xnats/PARITY.md) | 98 | Pinned nats-server and nats.go: raw protocol inputs, headers, delivery limits, queues, request/reply and draining answered alike; sessions that reconnect, refuse oversized messages and report lost ones as nats.go does; healthy delivery while one subscriber stalls. 7 inputs refused by xnats alone |
| [xarrow](projects/xarrow/PARITY.md) | 98 | PyArrow 26.0.1 in both directions: all integer and float widths, dates, times, timestamps, durations, text, binary, lists and structs, as streams and files, with dictionaries read. 12,978 values read alike, 346 rewritten inputs compared, 82 refused ones, 48 of which PyArrow refuses too. Of the 319 files of arrow-testing 44 are read alike, 149 refused by both and 126 refused by xarrow for a named excluded feature. Filter, take, minimum and maximum agree on 166 batches |
| [xgrpc](projects/xgrpc/PARITY.md) | 95 | Typed messages from a protoc descriptor set against Go and pure-Python Protobuf: 112 named cases, 2,000 seeded messages, 66 descriptor sets judged by Go and protoc, and the official conformance cases: 6,287 of 6,358 pass, JSON included, 68 are skipped for a named reason and 3 recommended cases fail. 1,500 seeded messages written as JSON alike. Unary and streaming calls as client and as server, in all four pairings with gRPC for Go, over cleartext and TLS, a typed service among them |
| [xpg](projects/xpg/PARITY.md) | 67 | PostgreSQL 16.16 baseline and pinned 20devel. pgx and XSH run the same 166 steps of prepared statements, typed values, arrays, portals, limits, cancellation and errors with equal transcripts, and 32 steps of COPY, notices and notifications. SCRAM-SHA-256 and TLS logins, transactions and a pool against the pinned 20devel server |
| [xwasm](projects/xwasm/PARITY.md) | 169 | Pinned WABT: 4,225 execution results including float bits, 207 raw modules, 57 modules that use later features. wasm-tools agrees on 197 of the raw modules, and the 10 others differ for a listed reason. Of the official test suite 35,294 commands pass, 7,287 need a feature named as unsupported and none fail |
| [xcrdt](projects/xcrdt/PARITY.md) | 60 | Automerge 3.6.0 in both directions: nested maps, lists, text, counters and concurrent edits. 742 list and 401 document changes from seeded histories are byte-identical, damaged changes are refused or reload in Automerge, and every state agrees |
| [xical](projects/xical/PARITY.md) | 81 | Pinned libical: 1,025 fields of 14 calendars, parsed and emitted, 103 refused files, 31,351 time conversions in zones a calendar defines, 174,726 occurrences of 10,913 events, and the free and busy time of 150 calendars. Every zone of tzdata 2026f against Python's `zoneinfo` at 204,510 times |
| [xgeo](projects/xgeo/PARITY.md) | 56 | H3 C: IDs, point-to-cell and cell centers at resolutions 0-15, 3,178,980 hierarchy rows, 82,076 boundaries, 229,227 disk, ring and neighbor rows, 113,553 distance and path rows and 5,624 polygon coverage rows, all matching |

See the [feedback index](docs/feedback-index.md) for reproductions and
producer priorities and its consumption log for the producer fixes in use.

## License and provenance

Original code is under the [MIT license](LICENSE). Each project's
`reference.lock.json` records the reference revision and fixture sources.
Development oracles retain their own licenses. The resolution-zero H3
projection, coordinate constants and lookup tables are adapted from Uber's
H3 under [Apache-2.0](projects/xgeo/LICENSE-H3). See the
[H3 notice](projects/xgeo/NOTICE-H3). The pinned WebAssembly memory
fixtures were generated from the Apache-2.0 WebAssembly specification
tests as described in [Wasm parity](projects/xwasm/PARITY.md).
