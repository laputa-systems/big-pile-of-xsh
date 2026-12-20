# Roadmap — Big Pile of XSH

## Status

**Tier 2, owner-authorized parallel dogfood campaign, 2026-12-20.** Five initial independent lanes: xnats, xarrow, xgrpc, xpg, xwasm. No implementation or qualification at charter time. Start with PILE-0 and each lane's L0 immediately in parallel; implementation follows each lane's own admitted baseline. The [Fleet Creed](https://github.com/laputa-systems/stuff/blob/main/docs/charter.md), [XSH charter](https://github.com/laputa-systems/xsh/blob/master/docs/charter.md), and the [XSH roadmap](https://github.com/laputa-systems/xsh/blob/master/docs/roadmap.md) govern producer work. Tier 2 work does not replace or divert Tier 1 stabilization.

## Mission

Turn XSH into an unusually capable general-purpose systems language by building ambitious, independently useful implementations of real technologies in XSH itself. XMCP is the exemplar: a working external protocol, pinned independent reference implementations, executable conformance, measured performance, genuinely useful generic upstream improvements, and a tiny downstream dependency surface.

The primary product is **better XSH**, not five new production infrastructure services. Secondary products are lean libraries and tools with useful, objectively qualified feature parity. A lane that discovers a major limitation, produces a minimal reproducer and a quantified improvement, and resumes on the released fix is succeeding. A large superficial port, a simulated protocol, or a benchmark against itself is not.

Target reasonable, useful feature parity against **upstream default-branch tip**, not arbitrary old versions, while retaining an immutable comparison baseline per epoch. Record exact normative spec/corpus and reference commits, their licenses, hashes, required build inputs, supported features and exclusions. Review tip deltas at the end of each milestone; advance the oracle deliberately, not mid-experiment. Do not chase unstable proposals unless they are a separate, justified slice. Current tip observations below were obtained 2026-12-20; validate these or a newer exact tip at L0. Distinguish a source snapshot from a built, admitted oracle.

## Layout and parallel execution

One monorepo, five self-contained lanes at `projects/{xnats,xarrow,xgrpc,xpg,xwasm}/`. Each owns its README, compact parity/qualification ledger, source, tests, local fixtures, benchmarks and reference lock. Keep code reusable, but no common abstraction layer until two real consumers prove the need. Shared root tool pin, module path/config, Buildlib orchestration, CI and XSH feedback index are coordinator-owned. Lane-specific reference inputs live with the lane; use namespaced modules to prevent collisions. Do not introduce a package manager, generator framework, umbrella runtime or bespoke task system. Use XSH and Buildlib.

- Coordinator: establish the shared root bootstrap, exact XSH/xsht and Buildlib pins, CI entry points and integration discipline. Assign one disjoint lane per worker using usr and Stuff's existing ready/claim rules. No separate campaign coordinator per lane; use one integration owner.
- Five workers can start independent L0 inventory, fixture preparation, primitive probes and first implementation in parallel. No worker must wait for another lane's feature completion. Each branches from main, writes only its subtree, and submits small reviewed slices. A shared-runtime change is a producer task, not a lane's private fork. Coordinate common-file changes and pin updates with the integrator.
- The common starting runtime is the released XSH/xsht pair already used by [XMCP](https://github.com/laputa-systems/xmcp/blob/16e8ce662edde00d8f45220e3a7e473571b67676/sources.lock.json): `release-8a71ca7db861e02176a6e5151621bd10395ed588`. Seed the exact six platform assets in the root lock. Buildlib's observed native XSH runner archive is [release-c92aedf9](https://github.com/laputa-systems/buildlib/releases/tag/release-c92aedf9ca574bcc4d25f2956d9f2fbd02b50e4f), SHA-256 `ebcbcab8e8da51941cb871c09fc5c68042057d9e7c8be1b6d3022e44d4e9477c`, 275801 bytes; qualify the combination, do not assume it. If a newer release has already passed the producer gate, coordinator may choose that instead with a recorded delta and requalification. No floating pins, ambient fallback or per-lane incompatible permanent toolchains.
- Bootstrap through current Buildlib XSH acquisition/task interfaces; verify bytes before execution, pin reference toolchains and package closures via approved fleet machinery. Keep acquisition separate from offline execution. Avoid the legacy Python-wheel adapter unless current policy explicitly requires it. Never put golden binaries or language runtimes on the production import path.
- Native Linux musl x86-64 and arm64, macOS arm64 where applicable. Linux-first independent progress; native qualification only, not emulator claims. No glibc fallback. Use local synthetic fixtures and loopback; no remote services, credentials, production data, production migrations or privileged operations. Test-only foreign executables are fine. Do not deploy network services.
- No automatic dispatch authority from the catalog. Owner authorizes this campaign's five lanes, within current orchestration/claim policy. Upstream work is coordinated via existing producer owners, not unsolicited changes to the strategic universe.

## PILE-0 — shared foundation (coordinator, parallel with L0)

- [ ] Verify pinned XSH/xsht and Buildlib runner; implement the smallest reproducible offline bootstrap using current Buildlib contracts. Add root Buildlib profiles (fast checks, per-lane checks, integration/qualification, opt-in performance), xsht configuration and CI on the fleet platform floor. Run real commands; no false green empty-test lanes.
- [ ] Choose license and document upstream reference/fixture provenance before distribution; no wholesale code import. Add scoped repomod policy checks and tracked lock metadata. No production dependencies beyond XSH and explicitly approved fleet-native substrate exposed through XSH.
- [ ] Establish lane-local reference inventories and a single feedback index with immutable XSH revisions, upstream issue links, reproduction and fix consumption evidence. Prefer a small Markdown table or existing machine-readable fleet tooling, not a new dashboard.
- [ ] Record baseline test selection, pass/fail/skip counts and resource limits. CI must test the changed lane and affected consumers; a shared runtime repin exercises all active lanes. Use existing selective-test infrastructure where valid and periodically run the complete suite.
- [ ] Confirm representative tests execute from a relocated clean checkout with admitted artifacts and network disabled. Keep benchmark runs separate from cheap PR gates; use stable hardware, repeated alternating trials, equivalent semantics and recorded hardware/OS/compiler/cache.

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

## Additional candidates — research queue, not active lanes

These are deliberately not prerequisites to the five owner-approved lanes. Reassess after first vertical slices and only activate with a distinct scope and owner approval.

- **xcrdt:** Automerge-compatible document/change codec, merge and offline sync, using [Automerge](https://github.com/automerge/automerge) (observed tip `bc2d09ef52672fc7b1453d249c2995e9345ea381`) as oracle. Causal DAGs, deterministic merge, snapshots and compaction, persistent collections, efficient structural sharing, binary deltas and property tests across replica orderings. Not a filesystem sync service or another agent mailbox; no new distributed service. Potential local agent notes or collaborative documents; establish consumer later.
- **xical:** iCalendar recurrence/time-zone engine with import/export, recurrence expansion, overrides and free/busy calculations, against RFC 5545 and [libical](https://github.com/libical/libical) (observed tip `c85a50a9dfb5eb930cf9a28ae26b36ce17d089a9`), pinned tzdata and independent date vectors. Pressure temporal semantics, DST, Unicode, streaming parsers and deterministic calendar arithmetic. No calendar server or remote account integration.
- **xgeo:** H3-compatible hierarchical geospatial indexing and geometry utilities against [H3](https://github.com/uber/h3) (observed tip `c9ab993df3ce1b138801043ac8b151e5e9a5368d`). Stress fixed-width bit operations, spherical geometry, FP edge cases, vectorized batch calculations and topology. No GIS platform, map renderer or routing engine. Strong numeric complement to Arrow/Wasm but first demonstrate new capability, not overlapping work.

## Campaign exit and maintenance

Accept each lane separately when its scoped core has externally qualified parity, tested limits, reproducible baseline/optimized comparison and a useful local demo. The umbrella campaign finishes when all five have accepted scoped cores or an explicit owner-reviewed feasibility disposition, root fleet/CI gates are satisfied, and each producer deficiency is linked to a resolved, deferred or actively owned upstream outcome with evidence. Do not disguise a blocked required feature as acceptance. No feature-count vanity or obligation to chase every upstream extension. Then maintain on demand, refresh goldens deliberately, and spin out a library only on demonstrated independent adoption.

Resume: PILE-0 plus N0/A0/G0/P0/W0 concurrently, then five independent first vertical slices. All oracle hashes above are observations, not test results. No code, CI or performance has been qualified by this charter.
