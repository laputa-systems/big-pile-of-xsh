# XSH deficiencies found by xnats (L1)

All reproducers are against XSH/xsht `release-8a71ca7db861e02176a6e5151621bd10395ed588`
(aarch64-apple-darwin). Deduplicated against the probe files in `probes/`.
Classifications: bug / perf / feature / tooling. No upstream issue was filed
from this lane; these are local findings pending producer triage.

## XNATS-1 — No task, channel, or shared-mutable-state primitive (feature, high)

- **Expected:** A server can spawn concurrent per-connection workers sharing a
  subscription registry (the normal NATS server shape).
- **Observed:** `par-map` is the only parallel primitive. A captured `var`
  write inside a `par-map` callback is a compile error
  (`check.par-map-captured-write`: "each worker runs on its own copy, so the
  write would be lost"). There is no channel, mutex, or atomic map in the
  API summary (45 modules, 1098 items).
- **Repro:** `probes/probe_parmap_state.xsh` (checks clean; the mutated variant
  fails with the error above).
- **Workaround (temporary, L1):** single-threaded poll loop using
  `accept(timeout: 0)` and `recv(timeout: 0)`; all state is local to the
  broker process. Throughput is poll-bound (~10k msg/s smoke).
- **Proposed generic contract:** typed channels + a shared-state primitive
  with explicit ownership, usable by any concurrent server (not NATS-specific).

## XNATS-2 — `recv(timeout: 0)` has no documented poll contract (docs, medium)

- **Expected:** A zero timeout on `recv`/`accept` should be documented as a
  non-blocking poll (Err = no data, `Ok(empty)` = EOF for `recv`).
- **Observed:** The API contract says "with one it fails with NetError.Timeout"
  without stating zero is a poll, nor that `Ok(empty)` means EOF. The
  distinction is load-bearing for the broker's event loop.
- **Repro:** `probes/probe_tcp_recv.xsh` — idle connection returns Err;
  closed connection returns `Ok` with length 0.
- **Workaround:** Verified empirically; recorded in probes.

## XNATS-3 — Top-level script re-runs after a propagated `?` call (bug, high)

- **Expected:** A plain script's top level executes once.
- **Observed:** A script whose top level calls a fallible proc and propagates
  with `?` (e.g. `print ${main()?}`) executes its top level **twice**: the
  second run re-runs the proc (a second `READY <port>` line with a different
  port, then a second `accept` timeout). The same script as `cli main` runs
  exactly once.
- **Repro:** `probes/probe_cli_main.xsh` documents the difference; observed
  with `print ${main()?}` where `main` calls `net.listen` + `accept`.
- **Workaround:** All entry points in this lane use `cli main`.

## XNATS-4 — `with` resource scope requires the `fs` effect (tooling, low)

- **Expected:** `with conn = net.connect(...)` should need `net` only.
- **Observed:** The checker requires the `fs` effect for any `with` scope,
  even for `TcpConnection`. Workaround: explicit `close()` calls (used
  throughout this lane).

## XNATS-5 — Error-variant construction and matching are non-obvious (tooling, low)

- Variants are constructed only as `.Variant(...)` calls and matched only as
  `.Variant {...}` record patterns; qualified `Family.Variant` and bare
  `Variant` forms are rejected with several distinct diagnostics. This cost
  several probe iterations. The diagnostics are good, but the idiom is not
  discoverable from `xsht api` alone (no error-family example in the API
  output for custom errors).

## XNATS-6 — `??` on a `Result[T, Error]?` chain is rejected (tooling, low)

- `line?.utf8()? ?? "?"` fails: `?` does not apply to a nullable Result.
  Callers must null-guard first (`if line != null { ... }`). Minor friction
  in the duplex READY-line parsing; worked around with explicit guards.

## Not deficiencies

- `par-map` ordered output, `spawn run ... ?` + `wait`, and
  `process.spawn_duplex` + `read_stdout_line` all work as documented and are
  used by this lane.
