# Roadmap — Big Pile of XSH

## Status

**Tier 2, owner-authorized eight-lane dogfood campaign, 2026-12-20.** All eight lanes are accepted on XSH `93f6b993` since 2026-12-25 and are maintained on demand. The first lines of each parity ledger say what its core is, what uses it locally and where its limits are. 724 native tests and the native checks pass on Linux x86_64, Linux arm64 and macOS arm64, and the [oracles workflow](../.github/workflows/oracles.yml) runs all eight comparisons with the pinned references on the same three platforms whenever a reference or the tool pin changes. The [lane table](../README.md#independent-checks) has the counts and links the ledgers. Original code is [MIT licensed](../LICENSE). [Lane 9](#lane-9--xmcp-external-repository-added-2026-12-21) tracks the external XMCP repository. Check the [current main run](https://github.com/laputa-systems/big-pile-of-xsh/actions/workflows/ci.yml?query=branch%3Amain) for subsequent changes.

**Producer work.** The [feedback index](feedback-index.md) lists every finding with its state. The pinned release carries the campaign's own fixes: [#1020](https://github.com/laputa-systems/xsh/pull/1020), [#1031](https://github.com/laputa-systems/xsh/pull/1031), [#1042](https://github.com/laputa-systems/xsh/pull/1042), [#1125](https://github.com/laputa-systems/xsh/pull/1125), [#1197](https://github.com/laputa-systems/xsh/pull/1197), [#1260](https://github.com/laputa-systems/xsh/pull/1260) and [#1273](https://github.com/laputa-systems/xsh/pull/1273). The [README](../README.md#effect-of-xsh-1260-and-1273) has the paired comparisons. It also carries the networking calls, and three lanes use them since 2026-12-24:

- **xnats** waits for all its connections at once instead of asking each in turn ([#1353](https://github.com/laputa-systems/xsh/pull/1353), FB-6).
- **xpg** logs in with SCRAM-SHA-256 and over TLS (#1353, FB-8).
- **xgrpc** calls and serves gRPC over HTTP/2 ([#1375](https://github.com/laputa-systems/xsh/pull/1375), FB-7).

**Open.** The target of three scalar calls for every other call ([FB-20](feedback-index.md)) was dropped on 2026-12-23: call cost is worked on where a whole consumer workload shows the need. A peer that sends HTTP/2 pings and never reads can no longer end an XSH process: the pinned release uses Smolith 0.4.0, which has the fix (XSH-627). That Smolith release also lets XSH drop its own check of what left a stream (FB-55). Two targets of this roadmap are not met: 100,000 messages a second for xnats, which carries 6,000 to 10,000, and the 10 million records of xarrow's A3, where 1 million is the largest table tested. Compressed gRPC messages and Automerge's saved documents wait for compression of bytes in memory ([FB-63](feedback-index.md)). `dev/bench` times six lanes and the codecs of the other two, whose larger jobs need a peer or a server.

Reproduce from a fresh checkout with `dev/check` and the root native test command in the README. For the offline proof pre-acquire and verify the matched tools, mount the checkout and runner read-only in the native Alpine 3.20 arm64 image (`sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc`) with `--network none`, put the matching musl pair first on PATH, set XSH_MODULE_PATH empty and XSH_PREPARED_CACHE off, then run `xsh /runner/buildlib.xsh check dev --json` and `xsht test` at the root. Tests require loopback. The per-lane limit is 120 seconds with two Buildlib jobs.

The [Fleet Creed](https://github.com/laputa-systems/stuff/blob/main/docs/charter.md), [XSH charter](https://github.com/laputa-systems/xsh/blob/master/docs/charter.md), and [XSH roadmap](https://github.com/laputa-systems/xsh/blob/master/docs/roadmap.md) govern producer work. Tier 2 work does not replace or divert Tier 1 stabilization.

## Mission

Turn XSH into an unusually capable general-purpose systems language by building ambitious, independently useful implementations of real technologies in XSH itself. XMCP is the exemplar: a working external protocol, pinned independent reference implementations, executable conformance, measured performance, genuinely useful generic upstream improvements, and a tiny downstream dependency surface.

The primary product is **better XSH**, not eight new production infrastructure services. Secondary products are lean libraries and tools with useful, objectively qualified feature parity. A lane that discovers a major limitation, produces a minimal reproducer and a quantified improvement, and resumes on the released fix is succeeding. A large superficial port, a simulated protocol, or a benchmark against itself is not.

Target reasonable, useful feature parity against **upstream default-branch tip**, not arbitrary old versions, while retaining an immutable comparison baseline per epoch. Record exact normative spec/corpus and reference commits, their licenses, hashes, required build inputs, supported features and exclusions. Review tip deltas at the end of each milestone; advance the oracle deliberately, not mid-experiment. Do not chase unstable proposals unless they are a separate, justified slice. Current tip observations below were obtained 2026-12-20; validate these or a newer exact tip at L0. Distinguish a source snapshot from a built, admitted oracle.

## Layout and parallel execution

One monorepo, eight self-contained lanes at `projects/{xnats,xarrow,xgrpc,xpg,xwasm,xcrdt,xical,xgeo}/`. Each owns its README, compact parity/qualification ledger, source, tests, local fixtures, benchmarks and reference lock. Keep code reusable, but no common abstraction layer until two real consumers prove the need. Shared root tool pin, module path/config, Buildlib orchestration, CI and XSH feedback index are coordinator-owned. Lane-specific reference inputs live with the lane; use namespaced modules to prevent collisions. Do not introduce a package manager, generator framework, umbrella runtime or bespoke task system. Use XSH and Buildlib.

- Coordinator: establish the shared root bootstrap, exact XSH/xsht and Buildlib pins, CI entry points and integration discipline. Assign one disjoint lane per worker using usr and Stuff's existing ready/claim rules. No separate campaign coordinator per lane; use one integration owner.
- Workers can start independent L0 inventory, fixture preparation, primitive probes and first implementation in parallel. No worker must wait for another lane's feature completion. Each branches from main, writes only its subtree, and submits small reviewed slices. A shared-runtime change is a producer task, not a lane's private fork. Coordinate common-file changes and pin updates with the integrator.
- The common starting runtime is the released XSH/xsht pair already used by [XMCP](https://github.com/laputa-systems/xmcp/blob/16e8ce662edde00d8f45220e3a7e473571b67676/sources.lock.json): `release-8a71ca7db861e02176a6e5151621bd10395ed588`. Seed the exact six platform assets in the root lock. Buildlib's observed native XSH runner archive is [release-c92aedf9](https://github.com/laputa-systems/buildlib/releases/tag/release-c92aedf9ca574bcc4d25f2956d9f2fbd02b50e4f), SHA-256 `ebcbcab8e8da51941cb871c09fc5c68042057d9e7c8be1b6d3022e44d4e9477c`, 275801 bytes; qualify the combination, do not assume it. If a newer release has already passed the producer gate, coordinator may choose that instead with a recorded delta and requalification. No floating pins, ambient fallback or per-lane incompatible permanent toolchains.
- Bootstrap through current Buildlib XSH acquisition/task interfaces; verify bytes before execution, pin reference toolchains and package closures via approved fleet machinery. Keep acquisition separate from offline execution. Avoid the legacy Python-wheel adapter unless current policy explicitly requires it. Never put golden binaries or language runtimes on the production import path.
- Native Linux musl x86-64 and arm64, macOS arm64 where applicable. Linux-first independent progress; native qualification only, not emulator claims. No glibc fallback. Use local synthetic fixtures and loopback; no remote services, credentials, production data, production migrations or privileged operations. Test-only foreign executables are fine. Do not deploy network services.
- No automatic dispatch authority from the catalog. Owner authorizes this campaign's eight lanes, within current orchestration/claim policy. Upstream work is coordinated via existing producer owners, not unsolicited changes to the strategic universe.

## PILE-0 — shared foundation (coordinator, parallel with L0)

- [x] Verify pinned XSH/xsht and Buildlib runner; implement the smallest reproducible offline bootstrap using current Buildlib contracts. Add root Buildlib profiles (fast checks, per-lane checks, integration/qualification, opt-in performance), xsht configuration and CI on the fleet platform floor. Run real commands; no false green empty-test lanes.
- [x] Choose license and document upstream reference/fixture provenance before distribution; no wholesale code import. Add scoped repomod policy checks and tracked lock metadata. No production dependencies beyond XSH and explicitly approved fleet-native substrate exposed through XSH.
- [x] Establish lane-local reference inventories and a single feedback index with immutable XSH revisions, upstream issue links, reproduction and fix consumption evidence. Prefer a small Markdown table or existing machine-readable fleet tooling, not a new dashboard.
- [x] Record baseline test selection, pass/fail/skip counts and resource limits. CI must test the changed lane and affected consumers; a shared runtime repin exercises all active lanes. Use existing selective-test infrastructure where valid and periodically run the complete suite.
- [x] Confirm representative tests execute from a relocated clean checkout with admitted artifacts and network disabled. Keep benchmark runs separate from cheap PR gates; use stable hardware, repeated alternating trials, equivalent semantics and recorded hardware/OS/compiler/cache.

## Common lane contract

Every lane follows L0–L4, independent of the others:

- **L0 — inventory and feasibility.** Pin current reference tips, relevant specifications and test corpora; identify the externally observable core, required vs optional vs explicitly excluded features. Inventory actual XSH APIs with `xsht api` and compiler-checked probes, not speculation. Establish one smallest reproducible reference workload, baseline and fixture. Freeze the initial parity denominator; record changes to it with reasons.
- **L1 — vertical slice.** Implement a small end-to-end native slice; independently compare bytes, output or behavior against the golden, not merely native round-trip. Prove failure handling and bounded resources. Record XSH deficiencies early.
- **L2 — core parity.** Complete the lane's defined feature matrix; prove differential/interoperability cases, relevant official conformance, native tests and negative cases on controlled inputs. Required cases cannot be silently skipped or relabeled optional. Each unsupported feature has an explicit diagnostic or documented behavior, not a silent success.
- **L3 — performance and producer feedback.** Profile native code against equivalent reference workloads. Attribute costs to XSH runtime, standard primitives, algorithm or implementation; report cold/warm startup, wall/CPU, RSS, allocation/copying where available, latency and throughput as applicable. Set ambitious targets after the baseline; correctness precedes throughput. File real generic deficiencies upstream, coordinate fix ownership, qualify and repin. Record before/after evidence with the same workload. Do not invent language features or make a private shadow runtime to hit numbers.
- **L4 — acceptance.** Re-run required core tests against the current pinned oracle and released common runtime, including representative native platforms. Demonstrate an importing XSH consumer or useful CLI on local/synthetic data, document limits, package where useful, and move to demand-driven maintenance. If a real blocker remains, finish independent work and leave it open with owner/condition. Core parity is not full upstream feature parity or a production readiness claim.

The parity ledger records feature/spec/test, requiredness, status, exact refs, observed result, unsupported cases, XSH issue and evidence. Test pyramid: small pure/property tests, differential vectors, local integration, official corpus and sustained stress. No test may require a live external service. Fuzz/property cases use bounded generated inputs and isolated processes. Do not run untrusted programs with host access.

## Initial lane 1 — xnats: NATS Core broker and client

**Objective:** build a genuinely interoperable, bounded single-node message broker and idiomatic XSH SDK. Stress XSH's concurrency, state, channels, timers, queues, cancellation, scheduling and allocation behavior. This is a protocol implementation, not a replacement for Stuff's fleet coordination policy or Niceforge's scheduler.

Normative [NATS protocol](https://docs.nats.io/reference/reference-protocols/nats-protocol); goldens [nats-server](https://github.com/nats-io/nats-server) at `99d56b4888e14d33fa42bae3cf9cc3e81607291f` and [nats.go](https://github.com/nats-io/nats.go) at `c1987b6bbd3945da51644f0e176c154b605d4bad`.

- N0: pin wire/spec and Go tools; establish native listener/client, incremental bounded parsing and owned connection/worker lifecycle. Inventory shared state and event-loop primitives; do not assume par-map is a high-fanout scheduler.
- N1: protocol handshake, PING/PONG, publish/subscribe and request/reply; both official client -> XSH broker and XSH client -> official broker, real local connections, binary payloads, cleanup.
- N2: wildcards, queue groups, subscription removal, headers/replies, reconnect/lifecycle, delivery ordering and documented at-most-once semantics; controlled authentication/TLS boundary with maintained primitives, explicit configuration; slow consumer isolation, limits and expiry. Use official client behavior tests and a scoped server feature inventory. No public exposure.
- N3: throughput, fan-out, connection churn, idle RSS/connection, p95/p99 latency, fairness, CPU/message and memory slope. Aspirational first targets 10,000 idle local clients and 100k small messages/s with defined fan-out and hardware; compare same semantics with Go. Prove bounded resources, not just connection count.
- N4: optional single-node JetStream feasibility only after Core acceptance, covering durable append/ack/replay and crash-consistent recovery with precise scope. No full JetStream claim, clustering, consensus, MQTT, federation or replacement of fleet coordination without a separate decision.

Likely XSH yield: low-overhead tasks, typed channels and shared immutable buffers, safe synchronized state, readiness/timers, efficient maps/tries, queue backpressure. Prove before proposing. Example consumer: local build-event or synthetic CI telemetry stream.

## Initial lane 2 — xarrow: Arrow IPC and columnar computation

**Objective:** binary-compatible typed columnar data, IPC and an efficient minimal compute toolkit in XSH, not a new database or full NumPy/Arrow reimplementation.

Normative [Arrow columnar and IPC format](https://arrow.apache.org/docs/format/Columnar.html); [Apache Arrow](https://github.com/apache/arrow) at `76a9290ff3e602f9ce361ba6696f919a0b03583a`, [arrow-testing](https://github.com/apache/arrow-testing) at `5a26d35785ff8761e56d79eebff971f6f737e18c`, [arrow-rs](https://github.com/apache/arrow-rs) at `84c8e82d859f9aeaf864a6bbde946d971b3f7c80`. Use C++/PyArrow or arrow-rs as independent dev-only oracles and pinned integration fixtures.

- A0: inventory fixed-width scalars, null bitmaps, offsets, byte order, alignment, immutable buffer ownership, slices, typed arrays, mmap/streaming and FlatBuffers metadata.
- A1: primitive integer/float/bool/string arrays, validity, schemas and record batches; read/write Arrow IPC with independent cross-language fixture results. Binary metadata codec in XSH; no subprocess-based production codec.
- A2: lists, structs, dictionaries and common temporal types; chunked streams/files, nested and nullable data, slicing, filtering, take, sum/min/max/count, grouped aggregation if useful. Define exact null/overflow/NaN semantics. Validate invalid buffers and bound work before access. Record unsupported extension/dense union/compression/dictionary features; use existing maintained codecs where needed.
- A3: 10 million record workload, compare row-oriented XSH and native Arrow operations; report bytes copied, RSS, throughput, arithmetic cost, allocator behavior and scaling. Aim for linear resource growth, bounded streaming and competitive native bulk operations; do not claim zero-copy without proof.
- A4: meaningful synthetic Stats/CI analytics example. Parquet is a separately scoped next step only after IPC and compute acceptance; no SQL query engine, distributed analytics, DataFrame DSL or competing storage engine.

Likely XSH yield: unboxed typed arrays, efficient binary views, endian codecs, buffer sharing/mapping, numeric correctness, bulk primitives and vectorization. Prefer generic XSH facilities; keep Arrow semantics in xarrow.

## Initial lane 3 — xgrpc: gRPC and Protocol Buffers

**Objective:** typed Protobuf codec and useful native gRPC client/server SDK, independently qualified for unary and streaming RPCs. Reuse fleet HTTP/2 substrate (Smolith and existing XSH network primitives); do not build another competing transport library.

Normative [Protobuf encoding](https://protobuf.dev/programming-guides/encoding/) and [gRPC protocol](https://github.com/grpc/grpc/blob/master/doc/PROTOCOL-HTTP2.md); [protobuf](https://github.com/protocolbuffers/protobuf) at `20dfe2534ce6e21747915d293b49d606d0dac741`, [grpc-go](https://github.com/grpc/grpc-go) at `80aaccd1c86767b29ba11a7a2486a4c6a5fba51b`. Pin protocol doc and official conformance/interoperability inputs at L0.

- G0: scope schema/descriptor parsing and code generation (proto3 and common Editions semantics at pinned tip), bounded varints/fixed fields, HTTP/2 bidirectional streaming and per-stream flow control. Audit existing fleet HTTP/2 producer before proposing generic XSH exposure.
- G1: native binary codec with golden descriptor and message fixtures; scalar, string, bytes, nested, repeated/packed, enum and unknown fields; deterministic encoding where contract specifies. Prove decoder interoperability, not byte equality where encodings are equivalent.
- G2: maps, oneof, presence, evolution and common well-known types; generated typed bindings or explicit descriptors; unary, server-streaming, client-streaming and bidirectional calls; metadata/status/trailers, deadlines, cancellation, flow control and supported compression/TLS via owned primitives. Both directions with grpc-go and official conformance/interoperability fixtures. No custom cryptography.
- G3: concurrent streams, cancellation/cleanup, large typed messages, latency/CPU per call, allocated bytes and throughput vs equivalent Go fixtures. Prove fair scheduling and bounded queues; test connection reuse.
- G4: small typed service/consumer on loopback; publish reusable codec independently within monorepo. Exclude service mesh, proxy/load balancer, full language plugin ecosystem, gRPC-Web and production deployment.

Likely XSH yield: fast typed binary codecs, descriptor-driven generation, multiplexed I/O, per-stream resource lifetime, deadlines, backpressure and transport abstraction. Coordinate overlapping buffer work with xarrow/xwasm and overlapping task work with xnats via XSH rather than private shared hacks.

## Initial lane 4 — xpg: PostgreSQL native client

**Objective:** useful PostgreSQL client SDK and minimal CLI, not a DBMS, ORM or substitute for the fleet's SQLite/Turso work. PostgreSQL is an oracle and dev-only server.

Normative [PostgreSQL frontend/backend protocol](https://www.postgresql.org/docs/current/protocol.html), [libpq](https://www.postgresql.org/docs/current/libpq.html); [PostgreSQL](https://github.com/postgres/postgres) at `db455816e5287d1d29fb1ca1f3fb8e25a58d4296`, [pgx](https://github.com/jackc/pgx) at `e2af963a22aee973e9c4c407c2037c0fb78b65b3`. Use exact tip build with corresponding protocol docs or a pinned supported reference release alongside it.

- P0: inventory protocol versions, auth/TLS availability, typed numeric/time values, binary framing, streaming results, scoped cleanup; local isolated database fixture with synthetic data.
- P1: connect, negotiate, supported maintained authentication/TLS primitives; simple query, row descriptions, errors and ReadyForQuery, clean termination. Compare values/errors to libpq/pgx against a real local reference server.
- P2: extended query Parse/Bind/Execute/Sync, prepared statements, parameter binding (no string interpolation of untrusted data), typed binary/text results, NULLs, arrays, common date/time/numeric/UUID/JSON types, transactions and rollback, notices, cancellation, COPY in/out, bounded streaming and minimal connection pooling with health and reset semantics. Record extensions and uncommon types as explicit limits. No production credentials or real databases.
- P3: benchmark round-trip latency, rows/sec, COPY, large result memory, pooled connection churn, CPU/row; demonstrate cleanup on transaction failure, server disconnect and cancellation. Compare identical SQL and result materialization to libpq/pgx, not a database server benchmark.
- P4: typed importing example and minimal CLI on synthetic data. No SQL engine, ORM, migrations framework, query planner or replication server. Do not invent a fleet migration without a named consumer.

Likely XSH yield: scoped resource/transaction semantics, typed streaming, exact decimal/date/time representation, reusable binary codecs, connection pooling, error handling and bounded cleanup.

## Initial lane 5 — xwasm: WebAssembly toolkit and reference interpreter

**Objective:** rigorous Wasm binary format, validation and execution semantics dogfood, not a production sandbox or replacement for Stuff's Wasm host or Forge compiler research.

Normative [WebAssembly specification](https://github.com/WebAssembly/spec) at `281d7a72812a99624ab144b791c8349833ec2bb8`; goldens [WABT](https://github.com/WebAssembly/wabt) at `4fdb5de2550cb2816fbeb2c84de5d7b55d469257`, [wasm-tools](https://github.com/bytecodealliance/wasm-tools) at `c42b6f1e79b4aa64cc5fa570d4bcaba3139a5f2c`. Identify core specification version and stable features represented at tip; record proposals individually.

- W0: inventory fixed-width integer arithmetic, floats, bit operations, binary views, discriminated unions, recursion/type checking, exact traps and execution budgets. Pin official spec tests and reference tooling; use authored or upstream test modules only.
- W1: binary decoder/encoder and structural inspection; sections, LEB128, instructions and types; independently compare valid/invalid files with WABT and wasm-tools.
- W2: core validation of types, functions, stack/control flow, imports/exports and memory/table declarations. Run relevant official tests including rejected modules. Establish required feature denominator; newer stable features (SIMD, reference types, multi-memory, GC etc.) get explicit applicability dispositions rather than silently claiming full current Wasm.
- W3: small reference interpreter for a defined core (integer/float, control, memory, calls, tables and traps as scoped); deterministic, instruction and memory bounded, no host filesystem/network, no arbitrary imports. Run spec vectors; compare exact output and trap class to reference. No execution of unknown user modules or production isolation claims.
- W4: benchmark decoder, validator and interpreter using controlled kernels. Compare scaling and allocations vs native oracle, and XSH interpreter vs any qualified XSH native/AoT mode if available. Do not require native runtime throughput before the feasibility evidence. Deliver useful inspector; expand the reference interpreter only if it continues finding meaningful XSH deficiencies.

Likely XSH yield: exact fixed-width arithmetic, efficient buffer access, tagged unions and dispatch, recursive type reasoning, collection mutation, numeric semantics, native compilation evidence. No JIT, WASI, component runtime, sandbox or general compiler backend.

## Producer feedback loop (the primary acceptance measure)

For every verified XSH shortcoming record: lane and commit, exact producer release and platform, expected vs observed behavior, minimal independent XSH repro, bug/perf/feature/tooling classification, severity, measured evidence, proposed generic contract if applicable, existing issue/deduplication, owner and next action. Use XSH's owning issue/TODO policy; do not create duplicates or edit an auto-synced issue contrary to instructions. No issue based on a guess.

A runtime deficiency is not license for a permanent workaround: reduce it to a standalone test, coordinate through XSH's existing owner-authorized queue, continue independent lane work, qualify released fixes through Buildlib, run every affected lane and record the consumed revision and before/after result. A temporary test-only probe is allowed if isolated and removed once the producer lands. Shared fixes (binary buffers, structured concurrency, schema, numeric types, etc.) should be designed once for multiple real consumers, not five narrowly named features. Prefer existing facilities and fixes over language growth. Preserve the Tier 1 feature freeze and explicit exceptions; new general features need producer approval, not merely a downstream wish.

Track outcomes rather than ticket count: reproducible bugs found/fixed, generic capabilities consumed by two or more consumers, runtime CPU/RSS/correctness improvement on held workloads, required parity fraction and reproducible external cases. A failed feasibility verdict with a decisive reproducer is valuable; fake parity is not.

## Approved lane 6 — xcrdt: Automerge-compatible document model

**Objective:** offline replicated document library and binary change codec; exercise structural sharing, persistent collections, causal DAGs, exact deterministic merge and incremental computation. Not another filesystem sync daemon or agent mailbox.

Golden [Automerge](https://github.com/automerge/automerge) at observed tip `bc2d09ef52672fc7b1453d249c2995e9345ea381`; pin current tip, format documentation, Rust/JS reference tool and official fixtures at L0.

- C0: inventory supported document/change format, operation identity, causal dependencies, actor IDs, conflict semantics, map/list/text types, storage/copy cost and native testing primitives. Establish reference-generated changes for controlled documents.
- C1: create/edit map and list documents; encode/decode a defined change subset; independently import reference changes and compare normalized visible state/conflicts after merge in both directions.
- C2: concurrent edits, out-of-order/duplicate changes, dependency resolution, text operations, counters, snapshots, incremental exchange and bounded offline sync. Match pinned reference semantics for the declared core, including rejection/diagnosis of unsupported encodings; do not claim entire Automerge format if only a subset works.
- C3: randomized deterministic replica permutations, convergence/idempotence and official cross-implementation fixtures; benchmark 10k/100k small edits, branching histories, bytes copied, RSS and merge throughput against equivalent reference workloads. Treat structural sharing and mutable-buffer issues as generic producer findings.
- C4: demonstrate offline edits of a synthetic document and reconciliation; no network service, production sync or adoption without separate approval.

## Approved lane 7 — xical: iCalendar and temporal arithmetic

**Objective:** standards-correct calendar parsing, recurrence and timezone computations, not a scheduling service or account integration.

Normative RFC 5545 plus applicable updates, pinned tzdata; golden [libical](https://github.com/libical/libical) at observed tip `c85a50a9dfb5eb930cf9a28ae26b36ce17d089a9`; pin current tip and official/independent vectors at L0. Distinguish named-zone, UTC, floating, date-only and duration values.

- I0: probe XSH clock/civil date arithmetic, timezone resolution and Unicode/text/binary streaming; freeze supported recurrence fields, temporal semantics and independent timezone fixtures.
- I1: parse and emit VEVENT/VCALENDAR, folded lines, escaped strings and parameters, UTC/date-only/floating values; compare parsed fields and recurrence output against actual libical on controlled files.
- I2: RRULE/RDATE/EXDATE, overrides and exceptions, VTIMEZONE and named-zone semantics, DST gaps/folds, all-day events, durations and free/busy within explicit finite windows; preserve unrecognized data as required and document unsupported features.
- I3: differential vectors for month/year boundaries, leap years, calendar and timezone transitions, long recurrences and large files; benchmark bounded expansion, throughput and memory. Compare occurrence instants and civil semantics rather than arbitrary formatting.
- I4: offline CLI/library computing synthetic agenda windows; no daemon, external calendar account or scheduler replacement.

## Approved lane 8 — xgeo: H3 geospatial computation

**Objective:** H3-compatible hierarchical cell indexing and geometry utilities. Stress exact unsigned bit patterns, floating-point math, spherical geometry and bulk numeric execution.

Golden [H3](https://github.com/uber/h3) at observed tip `c9ab993df3ce1b138801043ac8b151e5e9a5368d`; pin latest default-branch revision, official test corpus and reference CLI/library at L0.

- H0: probe exact integer/bit semantics, trig functions, FP tolerance, array storage and bulk operations; establish reference vectors across resolutions including poles, antimeridian and pentagons.
- H1: encode/decode cell identifiers, validate indices, lat/lng to cell and cell center for a scoped resolution range; compare exact IDs and specified numeric tolerances with H3.
- H2: hierarchy (parent/children), boundaries, neighborhoods and distances where H3 defines them, pentagon exceptions, polygon coverage for bounded inputs, batch operations and error parity. Document unsupported cases and coordinate conventions.
- H3: official vectors, randomized differential geometry with fixed seeds and numeric tolerance justified by reference; benchmark bulk conversion and neighborhood queries (100k/1m points), memory/copying and scaling versus native H3.
- H4: synthetic spatial aggregation example, no map renderer, GIS platform, routing engine or production deployment. Reuse generic numeric and buffer capabilities validated by Arrow/Wasm rather than building independent math runtimes.

## Lane 9 — XMCP (external repository, added 2026-12-21)

**Objective:** keep [XMCP](https://github.com/laputa-systems/xmcp), the campaign's exemplar, current with the campaign's XSH and use it as a ninth dogfood lane. XMCP stays an independent Tier 2 repository with its own roadmap, charter and release. This repository does not relocate, vendor or duplicate it. Lane work lands in XMCP. This roadmap tracks only qualification, comparative measurement and producer feedback.

- X1: move XMCP from `release-8a71ca7db861e02176a6e5151621bd10395ed588` to the latest XSH release admitted here, currently `6a1d52c9`. Recheck [XSH #925](https://github.com/laputa-systems/xsh/pull/925) (persistent worker, serialized descriptor writes) against XMCP's transport and remove workarounds the release makes obsolete.
- X2: run XMCP's native tests, both SDK interoperability directions, protocol conformance, JSON Schema qualification and offline packaging on Linux musl x86-64, Linux musl arm64 and macOS arm64. macOS proof waits for the owner's Mac and stays pending, not waived.
- X3: re-establish the TypeScript SDK comparison under controlled, paired conditions. The historical figures, 2,510 against 16,110 sequential calls per second and 718 against 65 µs CPU per call, are a starting hypothesis, not a baseline. Rank the costs by profile and prefer generic XSH improvements over XMCP-local workarounds.
- X4: add XMCP workloads to this repository's comparative performance suite. Pin them by immutable XMCP commit and XSH release, never a branch.
- Use the [producer feedback loop](#producer-feedback-loop-the-primary-acceptance-measure) and the [feedback index](feedback-index.md) for any XSH deficiency it finds.

**Progress (2026-12-21):** [XMCP #7](https://github.com/laputa-systems/xmcp/pull/7), merged at `b3199126`, pins `763c36a8`. It replaces the locked stdio write loop with `unix.write_all_fd`. The per-call crash-isolation worker, typed queue bindings and marker-file cancellation stay because XSH still needs them. Native tests (54), both SDK interop directions, conformance, JSON Schema and offline packaging passed on Linux x86-64 and natively on Linux arm64. macOS arm64 passed in hosted CI only.

The busy-host stdio baseline used paired ratios over 15 rounds. Against the old pin, serial throughput rose from 2,038 to 2,696 calls per second, and CPU per call fell from 738 to 628 µs. The bench's context-switch count rose from 2.56 to 5.90 per call, but it summed live threads only; whole-process counts barely moved (XSH #959), and XMCP #9 drops the column. XSH #959 (merged 3e3d1e27) keeps par-map worker threads between stages: on the XMCP bench fixture CPU per call falls from 468 to 360 µs (0.78x over 6 rotating rounds) with page faults per call down from 13 to 0.01. [XMCP #10](https://github.com/laputa-systems/xmcp/pull/10), merged at `8ea07d16`, pins `6c3cd5e9`, which carries #959 and the FB-17 fix (#958; XMCP kept no workaround, so no code changed). Paired over 15 rotating rounds on Threadripper at load 3 to 6, on the old pin and the new pin against the TypeScript SDK, XMCP's stdio CPU per call fell from 420 to 293 µs (0.69x), serial throughput rose from 3,680 to 4,746 calls per second (1.34x) and 32 concurrent calls from 13,532 to 18,394 per second (1.36x). The SDK served 11,784 calls per second at 108 µs. Over stdio XMCP is now 2.5 times behind the SDK serially (3.2 times before), uses 2.7 times its CPU per call (3.9 times before), and reaches 0.97 of its throughput at 32 concurrent calls. Over HTTP nothing moved (CPU per call 408 µs on both pins, against 498 µs for the SDK), and XMCP served 1.3 times the SDK's throughput serially and 3.1 times at 32 concurrent calls. XMCP used 28 MiB at peak over stdio and 24 MiB over HTTP, against 219 and 307 MiB for the SDK.

Profiled costs, largest first:
1. The per-call worker: removing it cut CPU by 33%. This is generic XSH par-map stage cost (XSH-192).
2. Interpreted input schema validation: 56% of in-process answer time.
3. Boxed-value call overhead (XSH-191).
4. Dynamic JSON decoding.
5. Main-loop wakeups.

[XMCP #8](https://github.com/laputa-systems/xmcp/pull/8), merged at `4ecb45c8`, made five changes: it compiles input schemas at registration, computes capabilities and server identity once, indexes tools and types the queue items. Over stdio, user instructions per call fell from 2,578,000 to 1,804,000. In paired busy-host runs, serial throughput rose from 2,647 to 3,630 calls per second (×1.32), and CPU per call fell from 618 to 418 µs. The TypeScript SDK managed 11,459 calls per second at 143 µs. The XSH work list and the per-call worker account for about 740,000 instructions in the loop.

[XMCP #10](https://github.com/laputa-systems/xmcp/pull/10) pins `6c3cd5e9`; no FB-17 workaround existed to remove. [XMCP #11](https://github.com/laputa-systems/xmcp/pull/11), merged at `428ac28b`, cut the request path's own calls (inline decode, routing and reply construction, one output-schema check per declaring tool) and took instructions per `tools/call` from 1,715,500 to 1,304,300 (−24.0%). An independent review's 146-request differential matched main byte for byte; [#12](https://github.com/laputa-systems/xmcp/pull/12) adds the output-schema exemption tests it asked for. Paired busy-host stdio against the TypeScript SDK: serial 7,002 against 13,755 calls per second (0.54×), CPU per call 190 against 95 µs, and 32-wide 28,273 against 20,240 (1.39×). About 80% of what remains is XSH call and record-construction overhead (FB-20 to FB-22, XSH-558), plus an optional-proc-field lowering bug (FB-23, XSH-559) and a profiler gap for queue-fed `par-map` (FB-24, XSH-560). XMCP-side optimization stops here until an XSH release carries [XSH #970](https://github.com/laputa-systems/xsh/pull/970) (about 7% fewer instructions per call) and XSH-558; then re-pin, re-measure and move the suite's XMCP pin off `8ea07d16`.

[X4](#lane-9--xmcp-external-repository-added-2026-12-21) is in the comparative suite. `sources.lock.json` pins XMCP `48a29951` by archive digest and size, `dev/acquire-xmcp` fetches it once and `dev/bench --only xmcp [runner]` runs in-process dispatch (1 and 31 tools) and a stdio round trip driven by an XSH client, each output checked against an independently computed digest. The [README](../README.md#xmcp-workloads) has the paired runs. `86778977` against `763c36a8` were under 0.2% apart in instructions. `763c36a8` against `6c3cd5e9`, at XMCP `8ea07d16`, left in-process dispatch unchanged and cut the stdio call from 2.68 to 2.59 million instructions and from 13.0 to 0.05 minor page faults, the effect of #959. The stdio server's live bytes at exit grew with call count in that run (3.4 MB at 256 calls, 20.4 MB at 1,024). This is not a leak. RssAnon stayed at 22 to 25 MiB from 256 to 16,384 calls, while the counter reached 356 MB. The `xsht runtime-stats` live-byte counter does not subtract memory freed by queue-fed `par-map` (FB-18).

[XMCP #14](https://github.com/laputa-systems/xmcp/pull/14), merged at `88ad74fb` with every Linux and macOS check green, pins `fefd5975`. The benchmark source then moved from `8ea07d16` to `88ad74fb` on an unchanged runtime: an in-process call fell from 957,000 to 608,000 instructions and a stdio call from 2.64 to 2.08 million, with the same replies ([README](../README.md#effect-of-newer-xmcp-sources)). [XMCP #16](https://github.com/laputa-systems/xmcp/pull/16), merged at `fc258e13`, pins `547ec45a` with every qualification count unchanged and 1.0% fewer instructions per stdio call; no XMCP code changed. [XMCP #17](https://github.com/laputa-systems/xmcp/pull/17), merged at `48a29951`, pins `6a1d52c9` with the same counts and another 1.0% fewer.

Non-goals: no agent framework or middleware, no real credentials (OAuth and schema qualification use synthetic credentials only) and no consumer migration to XMCP without owner authorization.

## Review checkpoint and steering (2026-12-20)

Cheap agents have demonstrated excellent implementation throughput. Keep them on bounded implementation and fixture work, with an independent stronger reviewer for semantic contracts, parity denominators and proposed upstream APIs. The bottleneck now is qualification and producer feedback, not additional source volume.

- **P0 integration** — keep hosted Linux x86-64, Linux arm64 and macOS arm64 green. Keep one Buildlib invocation per platform and all eight nonempty suites. Review selective scheduling when a full run becomes expensive. Retain MIT licensing, fleet lint and the opt-in performance profile.
- **P0 external oracles** — expand the scoped comparisons in the lane ledgers before broad L2 work. Prioritize tip builds for Arrow and Automerge, broader official Protobuf and Wasm corpora, both NATS directions, pgx comparison and representative calendar and spatial cases. A source lock or handwritten decoder alone cannot qualify a lane.
- **P0 producer triage:** turn the 14 feedback candidates into a reviewed, deduplicated upstream queue with standalone repros, exact revisions, severity and ownership. Use the [feedback index](feedback-index.md) for the FB-9 reduction, FB-10 withdrawal and FB-13 inference case. Assess cross-lane FB-1–5 binary/numeric facilities and FB-6 concurrency using measured examples; coordinate FB-7 HTTP/2 with its existing producer. Verify FB-8 against current APIs and maintained crypto/TLS substrate. Do not file blanket language redesign requests or duplicate active XSH work.
- **Specific correctness** — retain the corrected Protobuf [last-value and merge rules](https://protobuf.dev/programming-guides/encoding/#last-one-wins) and packed fixed-width tests. Broaden Wasm control-flow validation, check NATS slow consumers and queue fairness, extend Arrow coverage to malformed vectors and expand PostgreSQL real-server coverage. Keep xcrdt register, xical content-line and xgeo cell ID evidence scoped to the operations tested.
- **Performance:** establish paired profiles, not merely smoke rates. Avoid accumulating ad hoc arithmetic/float/byte-buffer implementations across lanes; prove shared requirements and coordinate minimal generic improvements. The first producer fix must be consumed and measured on at least one held workload before the campaign is called a success.
- Run eight lanes under existing usr session limits; schedule in waves rather than inventing capacity or starving ongoing lanes. The three newly approved lanes may start L0/L1 independently; do not hold the original five behind them.

## Campaign exit and maintenance

Lane 9 is accepted in XMCP under its own gates and does not change the eight-lane exit below. Accept each lane separately when its scoped core has externally qualified parity, tested limits, reproducible baseline/optimized comparison and a useful local demo. The umbrella campaign finishes when all eight have accepted scoped cores or an explicit owner-reviewed feasibility disposition, root fleet/CI gates are satisfied, and each producer deficiency is linked to a resolved, deferred or actively owned upstream outcome with evidence. Do not disguise a blocked required feature as acceptance. No feature-count vanity or obligation to chase every upstream extension. Then maintain on demand, refresh goldens deliberately, and spin out a library only on demonstrated independent adoption.

Resume with the [producer review order](feedback-index.md#producer-review-order), hosted native receipts and the remaining L0/L1 items in each ledger. Recheck the producer comparison when moving the shared pin. Require one qualified producer release and a measured downstream workload before calling this campaign successful.
