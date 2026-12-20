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
| [xnats](projects/xnats/PARITY.md) | 23 | Pinned nats-server and nats.go, including binary publish, queue delivery and request/reply |
| [xarrow](projects/xarrow/PARITY.md) | 57 | Five primitive columns in both directions with PyArrow 26.0.1 |
| [xgrpc](projects/xgrpc/PARITY.md) | 36 | Pinned Python Protobuf runtime and Go v1.36.12 wire cases, no RPC transport |
| [xpg](projects/xpg/PARITY.md) | 12 | PostgreSQL 16.16 and pinned 20devel, simple query, NULL and error recovery |
| [xwasm](projects/xwasm/PARITY.md) | 55 | Two official memory bounds and 11 synthetic load/store cases checked with pinned WABT |
| [xcrdt](projects/xcrdt/PARITY.md) | 5 | Automerge 3.6.0 register winners, concurrent values and causal overwrite |
| [xical](projects/xical/PARITY.md) | 5 | Two parameter-free property round trips with pinned libical |
| [xgeo](projects/xgeo/PARITY.md) | 3 | Eight H3 cases, including pentagons and malformed IDs, checked with pinned C library |

See the [feedback index](docs/feedback-index.md) for reproductions and
producer priorities. No upstream fix has been consumed.
