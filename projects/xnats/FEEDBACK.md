# XSH deficiencies found by xnats (L1/L2 gate)

The admitted lane pair is XSH/xsht `release-7c95adff24bae1f83d050945f2c0d57d4fd6b5cb`
(aarch64-apple-darwin), recorded in `reference.lock.json`. The concurrency and
socket findings below were checked against this pair and against the latest
local XSH source at `origin/master` `23549eaf87f398df9a298ec649d8a96bcfa37cc7`
(read with `git -C <xsh-checkout> show origin/master:path`; the only new
standard-function names since `7c95adff` are `bytes.pack_float`,
`bytes.pack_signed` and `bytes.unpack_signed`, so the `net`, `unix`, method and
stream-work-list API surface is unchanged).
Earlier reproducers were first recorded on `release-8a71ca7db861e02176a6e5151621bd10395ed588`;
that history is retained where it matters. Deduplicated against the probe files
in `probes/`. Classifications: bug / perf / feature / tooling. No upstream
issue was filed from this lane; these are local findings pending producer triage.

XSH sources below link to the XSH repository at `origin/master` `23549eaf`.
Lane files are the named files in this project's `src/` (`src/frame.xsh`,
`src/broker.xsh`, `src/server.xsh`, `src/client.xsh`, `src/client_demo.xsh`),
`tests/` and `probes/`.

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
- **Current-pin update (2026-12-20):** Still no task, channel, mutex, shared
  mutable state, or cross-worker queue at `7c95adff` or local `origin/master`
  `23549eaf` (45 modules, 1,102 queryable items; no channel/select/future
  names). Two narrower mechanisms exist: `List.to_queue()`/`Stream.push` is an
  owner-pushed, unbounded stream work list for one `for` loop over one `par-map`
  stage ([docs/SPEC.md:6091-6131](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/docs/SPEC.md#L6091-L6131), [src/runtime/eval/lowered_run/indexed_run/work_list.rs:54-71](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/eval/lowered_run/indexed_run/work_list.rs#L54-L71),
  [src/runtime/value.rs:1557-1588](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/value.rs#L1557-L1588)); a `par-map` callback cannot push to it
  (`par-map-captured-write`), and a push has no capacity or WouldBlock result.
  `TcpListener.accept` lets `par-map` workers share one listener, but each
  accepted `TcpConnection` is owned by one worker only
  ([crates/xsh-registry/src/signature/docs.rs:3109-3113](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-registry/src/signature/docs.rs#L3109-L3113),
  [src/modules/net_socket.rs:22-26,59-91](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/modules/net_socket.rs#L22-L26)). Neither provides a shared
  subscription registry or socket event loop; see XNATS-7 for the I/O-specific
  gap and the minimal generic producer contract.

## XNATS-2 — `recv(timeout: 0)` has no documented poll contract (docs, medium)

- **Observed** `xsht api method:TcpListener.accept` explicitly documents
  zero-timeout polling. `xsht api method:TcpConnection.recv` specifies
  EOF as an empty result and timeouts as NetError.Timeout, but does not
  explicitly describe the zero-timeout poll.
- **Repro:** `probes/probe_tcp_recv.xsh` — idle connection returns Err;
  closed connection returns `Ok` with length 0.
- **Workaround:** Verified empirically; recorded in probes.
- **Current-pin check:** `TcpConnection.recv` still documents only timeout
  failure and empty EOF, not the zero-timeout poll
  ([crates/xsh-registry/src/signature/docs.rs:3119-3121](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-registry/src/signature/docs.rs#L3119-L3121)). Native test
  `bounded_loopback_poll_contract` verifies idle timeouts and EOF.

## XNATS-3 — Explicit and implicit entry invocation (closed)

Run the following with the pinned xsh. Output is TOP, READY, 0, READY.
Renaming both occurrences of main to probe gives TOP, READY, 0.
Only the entry procedure runs twice. The original claim about top-level
replay after propagation is withdrawn.

```xsh
proc main() -> Result[Int] {
  print "READY"
  Ok(0)
}
print "TOP"
print ${main()?}
```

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

## XNATS-7 — Owned sockets lack multi-handle readiness and resumable writes (feature/perf, resolved)

**Resolved** by [XSH #1353](https://github.com/laputa-systems/xsh/pull/1353):
`net.wait_ready` waits on listeners and connections at once, and
`TcpConnection.send_some` returns the count of bytes taken. The broker uses both, see
[Waiting](PARITY.md#waiting). The entries below are the record of how it stood.

**Update on `fefd5975`:** the broker no longer waits for a stalled peer, see
[Slow consumers](PARITY.md#slow-consumers). The missing primitive is now narrow.
`send(data, timeout: 0ms)` already writes what the host takes and counts it, but
`NetError.Timeout` carries the count only in its text. Offering 16,777,216 bytes
to a peer that does not read fails after 5 ms with `send: sent 3919872 of
16777216 bytes`, and the peer then reads exactly 3,919,872. By the documented
contract alone, "some of data may then have been sent", so only one-byte sends
are safe to retry. Those take 4.4 us each, 0.23 MB/s, against about 1,800 MB/s
for 16 KiB sends. Wanted: a documented count, either a `sent: Int` field on the
timeout or a method that writes once and returns the number of bytes, as
`ProcessHandle.write_stdin` and `unix.write_fd` do. Readiness over several
connections would still replace the 2 ms sleep. The text below describes the
broker before this change.

- **Expected:** concurrent server I/O where a stalled peer does not block
  unrelated peers; readiness across many owned connections without one probe
  per connection; bounded per-connection outbound queuing; and explicit
  ownership, cancellation, backpressure and failure behavior at the producer
  boundary.
- **Observed (pin `7c95adff` and local `origin/master` `23549eaf`):**
  - `TcpConnection` exposes only `close`, `recv`, `send`, `shutdown` and
    `tls_accept` ([crates/xsh-registry/src/signature/methods.rs:1552-1590](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-registry/src/signature/methods.rs#L1552-L1590)).
    The implementation is already nonblocking per call, with the evaluator
    owning waits, deadlines, signals and cancellation
    ([src/modules/net_socket.rs:1-2](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/modules/net_socket.rs#L1-L2),
    [src/runtime/eval/lowered_run/module_net_socket.rs:459-483](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/eval/lowered_run/module_net_socket.rs#L459-L483)), but each
    call waits on exactly one socket (`attempt_connection` -> `wait_ready`
    poll on one fd, [src/runtime/eval/lowered_run/module_net_socket.rs:535-550](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/eval/lowered_run/module_net_socket.rs#L535-L550),
    [src/modules/net_socket.rs:312-329](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/modules/net_socket.rs#L312-L329)). A zero timeout is therefore only a per-handle
    non-blocking probe; there is no multi-handle readiness, select, or fd
    accessor on `TcpConnection`.
  - `send` waits for all bytes with a timeout. On timeout the failure message
    says `sent N of M bytes` but exposes no progress value or remaining
    buffer; docs state some bytes may have been sent
    ([src/runtime/eval/lowered_run/module_net_socket.rs:260-278](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/eval/lowered_run/module_net_socket.rs#L260-L278),
    [crates/xsh-registry/src/signature/docs.rs:3124-3127](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-registry/src/signature/docs.rs#L3124-L3127)). A caller cannot
    resume the remainder and can only close the connection.
  - The xnats broker is one evaluator. `poll_conns` calls `recv(..., timeout:
    0)` on each connection (`src/server.xsh:164-250`), while `deliver` walks
    targets serially and calls `send_or(..., timeout: 2s)`
    (`src/server.xsh:26-31,128-159`). A stalled subscriber therefore blocks
    the entire loop for up to two seconds and delays routing, PING/PONG and
    other clients. On timeout the broker closes the peer and drops its
    subscriptions without retrying (`src/server.xsh:135-140`), matching the
    Go oracle observation in `PARITY.md`.
- **Existing usable facilities and limits:**
  - Zero-timeout `accept` and `recv` work as non-blocking probes, and
    `TcpListener.accept` supports `par-map` workers sharing one listener
    ([crates/xsh-registry/src/signature/docs.rs:3109-3113](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-registry/src/signature/docs.rs#L3109-L3113),
    [src/modules/net_socket.rs:22-26,59-91](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/modules/net_socket.rs#L22-L26)). That scales the accept
    side, but a worker that owns a connection still waits on that connection's
    `send`/`recv`; handles cannot cross workers.
  - `par-map` work-list queues give bounded worker count, completion-ordered
    body delivery, and stop running items on cancel or failure
    ([docs/SPEC.md:6015-6058,6091-6131](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/docs/SPEC.md#L6015-L6058)). The queue itself is an unbounded
    `VecDeque` ([src/runtime/value.rs:1557-1588](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/value.rs#L1557-L1588)), owner-push only, and worker
    pushes are rejected
    ([src/runtime/eval/lowered_run/indexed_run/work_list.rs:54-71](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/eval/lowered_run/indexed_run/work_list.rs#L54-L71)); it is a
    task dispatcher, not a bounded multi-producer channel or event loop.
  - `unix.poll_fd`/`unix.poll_fds` are real level-triggered readiness waits
    for raw descriptor numbers with signal and timeout handling and no idle
    timer ([crates/xsh-registry/src/signature/modules.rs:3548-3557](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-registry/src/signature/modules.rs#L3548-L3557),
    [crates/xsh-registry/src/signature/docs.rs:1780-1787](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-registry/src/signature/docs.rs#L1780-L1787),
    [src/modules/unix/poll.rs:13,55-75](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/modules/unix/poll.rs#L13)). They are
    OS-specific, require an `Int` fd, cap out at 64 descriptors, and
    `TcpConnection` exposes no fd; they are not a portable lane dependency.
  - The HTTP `net` runtime already uses an evaluator-owned `async_executor`
    driver with bounded active/pending transport slots, `NetJob` wait/cancel
    consumption, and `receive_any`
    ([crates/xsh-net/src/runtime.rs:25-31,198-223](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/runtime.rs#L25-L31),
    [crates/xsh-registry/src/signature/docs.rs:633-637,3079-3082,3144-3147](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-registry/src/signature/docs.rs#L633-L637)).
    It is a useful implementation model for ownership, cancellation and
    backpressure, but it is HTTP-only and its transport work never runs XSH
    code.
  - The language deliberately has no futures, async callbacks, channels or
    event loops ([docs/SPEC.md:5615-5618](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/docs/SPEC.md#L5615-L5618), `docs/DESIGN.md:326-329`).
- **Bounded diagnostic and regression coverage:**
  `tests/concurrency_test.xsh` checks typed timeouts on idle zero-timeout
  accept and receive, then polls for data and EOF. Only typed timeouts are retried.
  `par_map_workers_accept_shared_listener` verifies one-evaluator
  shared-listener accept fan-in and connection ownership, and
  `work_list_queue_dispatches_owner_pushes` verifies the owner-driven
  work-list queue. A native stalled-peer timing assertion was deliberately not
  added because socket buffer capacity and scheduler time vary by host; the
  existing Go blocked-reader check and the source path above carry that
  evidence.
- **Minimal generic producer contract (proposed, not implemented):**
  - **Readiness and ownership:** a producer step selects readiness over a
    bounded set of owned portable handles (listener or connection, no raw fd),
    returning ready handles/events and preserving move-only ownership: each
    accepted connection and buffer has one owner, and no alias crosses a
    worker or scope boundary.
  - **Cancellation and deadlines:** cancellation, `within` deadlines, shutdown
    and scope exit reach both waiting and paused producer steps, end them with
    typed cancel/timeout results, and release every owned handle and queued
    item once. There is no permanent background worker or hidden retry after
    cancel.
  - **Backpressure:** producer queues/outboxes are bounded at construction
    (item and/or byte capacity). Submission reports a typed WouldBlock/Busy or
    applies a declared blocking policy instead of growing without bound;
    reading and dispatch pause while downstream is full. This is the explicit
    gap in the current unbounded owner queue.
  - **Failure paths:** EOF, host I/O error, malformed input, timeout, cancel
    and backpressure denial stay distinct. A partial write reports how many
    bytes were accepted and either retains the remaining owned bytes for
    resumption or requires the caller to close and drop the connection;
    accepted bytes are never duplicated or lost silently. The broker's
    current close-and-drop-subscriptions policy for a failed delivery is the
    deterministic fallback until a resumable writer exists.
  - **Scalable scheduling:** readiness multiplexing or a generic
    runtime-managed producer scheduler should replace O(N) zero-timeout
    polling per round and blocking per-socket waits for high idle connection
    counts, while remaining portable and not exposing OS-specific fds.
  No API names or production architecture changes are asserted here; this is
  the producer input for the next gate.

**Measured cost of having no readiness call (2026-12-22, `fefd5975`).**
`go test -run '^$' -bench Idle -benchtime=1x` in `oracle`, one run on a busy
shared 4-core x86_64 VM. All connections are idle for a second, then one of them
sends PING 200 times:

| Connections | nats-server CPU ms/s | xnats CPU ms/s | nats-server p50 | xnats p50 | xnats p99 |
|---:|---:|---:|---:|---:|---:|
| 1 | 1.1 | 71 | 18 us | 359 us | 2.6 ms |
| 16 | 1.4 | 123 | 25 us | 630 us | 2.9 ms |
| 64 | 0.8 | 242 | 22 us | 1,300 us | 5.0 ms |
| 256 | 1.1 | 512 | 12 us | 3,344 us | 5.6 ms |

At one message each 2.5 ms the broker uses 733 us of processor time a message
against 101 us in a burst; the rest is polling. The smallest contract that would
do, as a shape and not a proposed name:

    wait(listener: TcpListener?, connections: List[TcpConnection],
         writable: List[Int], timeout: Duration) -> Result[List[Int], NetError]

1. It returns when at least one handle can make progress, or an empty list when
   the time is up. The result holds positions in `connections`, and -1 for the
   listener.
2. A connection counts when `recv` would not time out: bytes, end of stream or
   an error. Those named in `writable` also count when `send` would take a byte.
3. It is level-triggered: what was not read is reported again, so nothing is
   lost if the caller stops early.
4. It borrows the handles for the call. It moves, closes and reads nothing.
5. Cancellation, signals and `within` end it as they end `recv`.
6. It takes thousands of handles. `unix.poll_fds` stops at 64 and needs
   descriptor numbers, which `TcpConnection` does not have.

With the documented count of a partial send, asked for above, that is all this
broker needs. It could then drop its sleep, its polling and `outbox.sent_prefix`.

## XNATS-8 — Rebuilding a record walks every list inside it (perf, high)

- **Expected:** `Box(blocks: box.blocks, count: box.count + 1)` shares the list,
  so its cost does not depend on the length.
- **Observed on `fefd5975`, x86_64, callgrind:** with `blocks: List[{data: Bytes,
  n: Int}]` one step costs 30,000 instructions at 10 elements and 1,280,000 at
  1,000. A spread, or `var next = box` followed by `next.count = 1`, costs half
  that. Passing and returning the record stays at 13,000, and changing a field of
  a local that is not shared at 7,000. Lists of `Int` or `Bytes` cost about 166
  per element, and nesting the list one record deeper does not help. FB-30 is the
  same walk for a store into the collection itself; here only another field
  changes.
- **Repro:**

  ```xsh
  type Block = {data: Bytes, n: Int}
  type Box = {blocks: List[Block], count: Int}
  pure build(box: Box) -> Box { Box(blocks: box.blocks, count: box.count + 1) }
  var box = Box(blocks: [Block(data: b"x", n: i) for i in range(1000)], count: 0)
  for _ in range(2000) { box = build(box) }
  print f"{box.count}"
  ```
- **Consequence:** the first outgoing queue kept one list entry for each 256
  frames, and each push got slower as the queue grew. The queue now merges its
  blocks so that the list stays short. The routing state is still rebuilt for
  each message, so its cost grows with the number of subscriptions.

## XNATS-9 — The two field shorthands are not explained by the parser (diagnostics, low)

- **Expected:** `{...record, a:}` works like `Point(a:, b: 2)`, or the message
  names the right spelling.
- **Observed on `fefd5975`:** a constructor takes `a:` and a record literal takes
  `a`. Writing `a:` in a literal gives only `parse.expected-expression`, and in a
  multi-line literal one more such error for each line that closes a bracket.
- **Repro:** `let a = 1` then `let p = {a:, b: 2}`. `{a, b: 2}` passes.

## Not deficiencies

- `par-map` ordered output, `spawn run ... ?` + `wait`, and
  `process.spawn_duplex` + `read_stdout_line` all work as documented and are
  used by this lane.
