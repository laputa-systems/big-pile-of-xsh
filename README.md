# big-pile-of-xsh

A monorepo of ambitious native XSH implementations, built to find and fix deficiencies in XSH through real interoperability, conformance and performance evidence.

Start with [the roadmap](docs/roadmap.md). Five independent lanes begin in parallel: xnats (NATS), xarrow (Arrow), xgrpc (gRPC/Protobuf), xpg (PostgreSQL client), xwasm (WebAssembly toolkit and reference interpreter).

The root [sources.lock.json](sources.lock.json) seeds the XSH/xsht pair already qualified by XMCP. Use the exact matched target assets and the Buildlib XSH runner pinned in the roadmap. Verify hashes before executing anything. The coordinator's first task is to admit these tools, implement the actual Buildlib bootstrap and per-lane gates, and establish CI. Workers can simultaneously prepare their own reference locks, native probes and first slices under projects/<lane>/.

Status: charter and seed pin only; no implementation, local/hosted qualification, or performance claim yet. See the roadmap for the scope and evidence gates.
