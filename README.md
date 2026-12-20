# big-pile-of-xsh

A monorepo of ambitious native XSH implementations, built to find and fix deficiencies in XSH through real interoperability, conformance and performance evidence.

Start with [the roadmap](docs/roadmap.md). Eight independent lanes: xnats (NATS), xarrow (Arrow), xgrpc (gRPC/Protobuf), xpg (PostgreSQL client), xwasm (WebAssembly toolkit and reference interpreter), xcrdt (Automerge), xical (iCalendar), xgeo (H3).

The root [sources.lock.json](sources.lock.json) seeds the XSH/xsht pair already qualified by XMCP. Use the exact matched target assets and the Buildlib XSH runner pinned in the roadmap. Verify hashes before executing anything. The coordinator's first task is to admit these tools, implement the actual Buildlib bootstrap and per-lane gates, and establish CI. Workers can simultaneously prepare their own reference locks, native probes and first slices under projects/<lane>/.

Status (2026-12-20): PILE-0 foundation implemented, qualification pending and the original five lanes have initial L1
vertical slice verified against the pinned pair
(`release-8a71ca7db861e02176a6e5151621bd10395ed588`):

| Lane | Tests | Interop evidence | Open blocker |
|------|-------|------------------|--------------|
| xnats | 19 | XSH client → official nats-server; raw-socket client → XSH broker | no task/channel primitive (poll loop) |
| xarrow | 49 | independent Python decoder vs golden stream; no foreign Arrow run | no PyArrow/arrow-rs admitted locally |
| xgrpc | 28 | Go `protowire` vectors from local module cache | no HTTP/2 substrate; no pinned oracle clone |
| xpg | 10 | independent mock backend; no real PostgreSQL on host | real-server interop unproven |
| xwasm | 42 | hand-computed fixtures, Python re-parse | no wat2wasm/wasm-tools locally |

Producer findings: 14 deduplicated deficiencies in
[docs/feedback-index.md](docs/feedback-index.md) (lane detail in each
`projects/<lane>/FEEDBACK.md`). No upstream issue filed yet; no fix consumed.
L2–L4, producer-fix consumption and performance qualification are next; see
the roadmap and each lane's `PARITY.md`.

Owner-approved next lanes: xcrdt, xical and xgeo. Begin their L0/L1 in parallel within existing worker limits. The original five still need external oracle qualification and producer feedback consumption; see the roadmap's review checkpoint.
