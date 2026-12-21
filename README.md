# big-pile-of-xsh

A monorepo of ambitious native XSH implementations, built to find and fix deficiencies in XSH through real interoperability, conformance and performance evidence.

Start with [the roadmap](docs/roadmap.md). Eight independent lanes: xnats (NATS), xarrow (Arrow), xgrpc (gRPC/Protobuf), xpg (PostgreSQL client), xwasm (WebAssembly toolkit and reference interpreter), xcrdt (Automerge), xical (iCalendar), xgeo (H3).

## Run the native gates

From the repository root, `dev/check` acquires the locked tools, verifies
their digests with sha256sum and runs Buildlib. Use `dev/check xpg` for one lane. The
full profile runs format checking, static checking, lint and all eight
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

Run `dev/check qualification` manually on macOS arm64. The eight
`oracle-<lane>` profiles can also run independently, for example
`dev/check oracle-xpg`. Each runs its native suite before the reference.
A failed prerequisite fails that run. The default profile stays offline
after acquisition and excludes these comparisons.

The [launcher](dev/oracle) uses the lane locks, fresh scratch directories
and loopback servers. It downloads and checks source archives and uses
Go modules with checked-in checksums. Use a non-root account with Go
1.27.5, Node 26.14, Python 3.14.11, uv, jaq, curl, sha256sum,
unzip, tar, CMake, Ninja, Make, Bison 3.8, Flex and a C/C++ toolchain.
On Apple Silicon Homebrew, prepend `/opt/homebrew/opt/bison/bin` to PATH.
Install the [pinned NATS server](projects/xnats/reference.lock.json)
with the recorded Go command. Set NATS_SERVER to its absolute path
if outside the default Go bin directory. The server digest, Python
wheel and protoc download currently target this host. The native
profile runs on all three supported platforms.

## Performance

Run `dev/check performance` for five trials at two sizes of H3
decoding and three sizes of Arrow, Protobuf and PostgreSQL wire conversion. Use `dev/bench /absolute/path/to/runner`
to alternate the locked interpreter with another executable accepting
the same script and arguments. Every trial checks the full output digest.
Divide rows by elapsed seconds for throughput. CPU and peak RSS include
startup and output. Short runs can fall below the timer resolution.
`python3.14 dev/encode_reference.py xarrow 1` prints 64 independent wire rows.
Bare invocation shows help and `--version` identifies the source by digest.

The [NATS benchmark](projects/xnats/PARITY.md) measures an idle broker
and verified message bursts. The codec benchmarks use `jaq` to report allocation counts
and bytes by phase from a separate, output-checked `xsht runtime-stats`
run on the pinned interpreter. Its timing is excluded. The optional
runner and NATS benchmark report no allocation counts.

## Independent checks

These are bounded comparisons. Each lane's parity ledger records its gaps.
Foreign tools stay outside the production import path.

| Lane | Native tests | Comparison |
|---|---:|---|
| [xnats](projects/xnats/PARITY.md) | 54 | Pinned nats-server and nats.go, including delivery limits, queues, request/reply and a stalled subscriber |
| [xarrow](projects/xarrow/PARITY.md) | 70 | Five primitive columns in both directions with PyArrow 26.0.1, including nullable sliced multi-batch streams |
| [xgrpc](projects/xgrpc/PARITY.md) | 52 | Pinned Python Protobuf runtime and Go v1.36.12 wire cases including float boundaries and descriptor metadata, no RPC transport |
| [xpg](projects/xpg/PARITY.md) | 24 | PostgreSQL 16.16 baseline and pinned 20devel, including pgx comparisons of nullable bound parameters, multiple results and error recovery on 20devel |
| [xwasm](projects/xwasm/PARITY.md) | 145 | Two official memory bounds, 68 WAT validation cases and select execution with pinned WABT |
| [xcrdt](projects/xcrdt/PARITY.md) | 28 | Six byte-identical scalar change pairs exported to Automerge, 16 Automerge 3.6.0 change fixtures, keyed conflicts, concurrent list inserts, dependencies, actor forks and replay |
| [xical](projects/xical/PARITY.md) | 36 | Pinned libical, 11 serialized content lines, five malformed cases and 67 daily, weekly and monthly recurrence instants |
| [xgeo](projects/xgeo/PARITY.md) | 16 | H3 C, 122 base cell centers, 3,968 IDs, 65,385 resolution-zero points and ten great-circle pairs |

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
