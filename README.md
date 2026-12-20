# big-pile-of-xsh

A monorepo of ambitious native XSH implementations, built to find and fix deficiencies in XSH through real interoperability, conformance and performance evidence.

Start with [the roadmap](docs/roadmap.md). Eight independent lanes: xnats (NATS), xarrow (Arrow), xgrpc (gRPC/Protobuf), xpg (PostgreSQL client), xwasm (WebAssembly toolkit and reference interpreter), xcrdt (Automerge), xical (iCalendar), xgeo (H3).

## Run the native gates

From the repository root, `dev/check` acquires the locked tools, verifies
their digests and runs Buildlib. Use `dev/check xpg` for one lane. The
full profile runs format checking, static checking, lint and all eight
nonempty suites. Each lane freezes discovered test IDs and rejects an
empty selection. The native workflow runs this profile once per platform.

For offline runs after acquisition, retain the directory reported by
`dev/acquire`. From the root, set PATH to include it first, clear
XSH_MODULE_PATH and set XSH_PREPARED_CACHE=off, then run
`xsh "$bin/buildlib/buildlib.xsh" check dev --json` with bin set to that
directory. A direct `xsht test` also discovers all eight test roots.

## Independent checks

These are bounded comparisons. Each lane's parity ledger records its gaps.
Foreign tools stay outside the production import path.

| Lane | Native tests | Comparison |
|---|---:|---|
| [xnats](projects/xnats/PARITY.md) | 40 | Pinned nats-server and nats.go, including queues, request/reply and a stalled subscriber |
| [xarrow](projects/xarrow/PARITY.md) | 67 | Five primitive columns in both directions with PyArrow 26.0.1, plus sliced input batches |
| [xgrpc](projects/xgrpc/PARITY.md) | 40 | Pinned Python Protobuf runtime and Go v1.36.12 wire cases including float boundaries, no RPC transport |
| [xpg](projects/xpg/PARITY.md) | 16 | PostgreSQL 16.16 baseline and pinned 20devel, including pgx comparisons of multiple results and error recovery on 20devel |
| [xwasm](projects/xwasm/PARITY.md) | 76 | Two official memory bounds, 11 load/store and 15 local cases, plus select execution with pinned WABT |
| [xcrdt](projects/xcrdt/PARITY.md) | 10 | Automerge 3.6.0 register conflicts, causal overwrite, branch merges and replay |
| [xical](projects/xical/PARITY.md) | 12 | Pinned libical, 11 serialized content lines and five malformed cases |
| [xgeo](projects/xgeo/PARITY.md) | 7 | 3,968 cell IDs across all base cells and resolutions checked with pinned H3 C library |

See the [feedback index](docs/feedback-index.md) for reproductions and
producer priorities. No upstream fix has been consumed.

## License and provenance

Original code is under the [MIT license](LICENSE). Each project's
`reference.lock.json` records the reference revision and fixture sources.
Development oracles retain their own licenses. The resolution-zero H3
projection, coordinate constants and lookup tables are adapted from Uber's
H3 under [Apache-2.0](projects/xgeo/LICENSE-H3). See the
[H3 notice](projects/xgeo/NOTICE-H3). The pinned WebAssembly memory
fixtures were generated from the Apache-2.0 WebAssembly specification
tests as described in [Wasm parity](projects/xwasm/PARITY.md).
