# Parity ledger — xnats (L1)

Denominator frozen at L1 (2026-12-20). Goldens: nats-server
`99d56b4888e14d33fa42bae3cf9cc3e81607291f`, nats.go
`c1987b6bbd3945da51644f0e176c154b605d4bad` (see `reference.lock.json`).
Spec: https://docs.nats.io/reference/reference-protocols/nats-protocol

| Feature | Required at L1 | Status | Evidence |
|---|---|---|---|
| INFO on connect | yes | done | `integration_test::handshake_and_ping`; Python raw-socket INFO capture |
| CONNECT handshake (JSON, malformed → close) | yes | done | `integration_test::malformed_input_closes_connection`; Python client |
| PING / PONG | yes | done | `handshake_and_ping`; `frame_test::ping_frame` |
| PUB / SUB / MSG delivery | yes | done | `pub_sub_delivery`; Python cross-connection test |
| Request/reply via `_INBOX` | yes | done | `request_reply` (responder + reply) |
| UNSUB | yes | done | `UNSUB sid` and bounded `UNSUB sid max_msgs` absolute delivery limits matching Go `parseSize`/`processUnsub` (`broker.unsub`, delivery cleanup in `broker.select_deliveries`); `broker_test::unsub_*`, `repeated_unsub_replaces_absolute_limit`; `integration_test::unsub_max_msgs_*`, `plain_unsub_removes_subscriber`; oracle `checkAutoUnsubscribe`; Python raw-socket UNSUB test |
| Wildcards `*` / `>` | yes | done | `wildcard_delivery`; Python `bar.*` + `>` test |
| Queue groups (one delivery per group) | yes | done | Least recently selected matching member per group (`broker_test::queue_group_round_robin_fairness`, `queue_groups_and_plain_subscribers_fanout`, `queue_group_shares_matching_wildcard_filters`); wire-level fairness, fanout and multiple groups (`integration_test::queue_group_rotates_fairly`, `queue_groups_fanout_to_competing_subscribers`); member removal (`broker_test::unsub_removes_member_and_preserves_rotation`, `connection_removal_only_drops_its_subscriptions`; `integration_test::queue_group_unsub_removes_member`, `queue_group_disconnect_removes_member`); one delivery on a single publication also covered by `TestOfficialClient` in [interop_test.go](oracle/interop_test.go). |
| Binary payloads | yes | done | `binary_payload`; `frame_test::binary_payload_preserved` |
| Incremental bounded parsing (split frames) | yes | done | `frame_test::incomplete_*`, `two_frames_in_one_buffer` |
| Malformed input handling (bad size, oversized, missing CRLF) | yes | done | `frame_test::bad_size_*`, `oversized_*`, `payload_without_crlf_*`; integration test |
| Owned connection lifecycle (EOF → drop subs) | yes | done | poll loop `remove_conn`; `drop_subs_for` |
| Slow-consumer isolation / per-conn outbox | no (L2) | excluded | See Next gate (L2) below and `FEEDBACK.md` XNATS-7; the L1 loop can pause up to two seconds per stalled peer |
| Headers (HPUB/HMSG) | no (L2) | excluded | parser rejects by kind fallthrough? No: HPUB/HMSG parsed but not dispatched (documented in FEEDBACK) |
| Auth / TLS | no (L2) | excluded | INFO advertises `auth_required:false` |
| Reconnect / backoff | no (L2) | excluded | client is single-shot |
| JetStream | no | excluded (N4) | — |
| Clustering / federation | no | excluded | — |
| MQTT | no | excluded | — |
| Throughput 100k msg/s | L3 target | not met | smoke: ~10.4k msg/s single connection (see README) |

Notes:

- `TestOfficialClient` in [interop_test.go](oracle/interop_test.go) ran against nats.go commit
  `c1987b6bbd3945da51644f0e176c154b605d4bad`, Go 1.27.5 darwin/arm64,
  with offline module resolution and the dependency checksums in `oracle/go.sum`.
  From `oracle`, run `GOPROXY=off go test -v` with the admitted `xsh` in PATH.
  It covers handshake, binary publish, ordinary subscription and one queue
  delivery plus binary request/reply using a second client connection. The
  queue check allows either member to receive the message and requires
  exactly one pending delivery after the flush. It also checks two alternating
  subjects sharing a queue name, four competing subscriptions, and a tail
  wildcard that must skip its bare prefix. `checkAutoUnsubscribe` drives the
  official client's `AutoUnsubscribe` for fresh, already-delivered, repeated
  replacement, below-delivered immediate and queue-group limits, verifying both
  the permitted deliveries and that no extra MSG frames arrive after cleanup.
  The blocked-reader probe uses a 4 KiB receive buffer and stops reading after
  PONG. The healthy subscriber received 96 ordered 128 KiB payloads while the
  stalled connection closed after a partial stream. A send timeout may have
  written a prefix, so the broker drops that connection and its subscriptions
  without retrying. The synchronous loop can still pause for two seconds per
  blocked peer. Native `clear_partial_frame_after_delivery` verifies the next
  publication after a multi-read payload.

- Each queue selects its least recently served matching subscription, breaking
  ties by subscription order. The last publication number is retained per
  connection and subscription ID and removed on unsubscribe or disconnect.
  This gives round-robin delivery for stable groups and avoids starvation when
  two disjoint sets of subscribers use the same queue name. Plain subscriptions fan out to every matching subscription,
  including multiple subscriptions on one connection. UNSUB and connection
  loss remove only that subscription's candidacy and leave other groups and
  remaining members rotating.

- `UNSUB sid [max_msgs]` follows nats-server semantics: a positive
  `max_msgs` greater than the subscription's already delivered count replaces
  the absolute limit, while omitted, zero, malformed, or not-greater-than-
  delivered limits unsubscribe immediately. Each subscription counts its own
  deliveries, including queue members. Reaching the limit still delivers that
  message, then removes the subscription and prunes its queue cursor; unknown
  or already-removed sids are ignored. The token accepts 1–9 decimal digits
  like the Go server's `parseSize`.

- `client.request` currently subscribes to a fresh inbox and waits for the
  next MSG on that connection; a responder on another connection is required
  for a full request/reply cycle (covered by the integration test, which
  drives both sides explicitly).
- HPUB/HMSG frames parse as frames but `handle_client_frame` returns
  `-ERR unknown protocol op` and closes the connection. That is an explicit
  diagnostic, not a silent success.

## Next gate (L2) — concurrent I/O and slow-consumer isolation

The L1 broker is a single-evaluator poll loop. `poll_conns` probes every
connection with `recv(timeout: 0)` (`src/server.xsh:164-250`), and `deliver`
walks selected targets serially with a two-second send timeout
(`src/server.xsh:26-31,128-159`). One stalled reader can therefore pause all
routing, PING/PONG and other clients until the timeout, then the broker closes
that peer and drops its subscriptions without retrying. This is recorded as
XNATS-7 in `FEEDBACK.md`; slow-consumer isolation and per-connection outboxes
remain excluded at L1 and are the first L2 work.

The latest local XSH source at `origin/master` `23549eaf` has the same
concurrency and socket API surface as the admitted `7c95adff` pair. Existing
usable pieces are narrow:

- Nonblocking socket internals plus evaluator-owned deadlines, signals and
  `within` cancellation; zero-timeout `accept`/`recv` are per-handle probes, not
  multi-handle readiness.
- `TcpListener.accept` shared by `par-map` workers, with each accepted
  `TcpConnection` owned by one worker; this helps accept fan-in only.
- Owner-pushed `List.to_queue`/`Stream.push` work lists with bounded worker
  count, completion-ordered body delivery and cancellation cleanup; the queue
  is unbounded and workers cannot push, so it is not a channel or event loop.
- `unix.poll_fd`/`unix.poll_fds` provide raw-fd readiness up to 64 descriptors
  but are OS-specific, require an int fd that `TcpConnection` does not expose,
  and are not a lane dependency.
- The HTTP `net` runtime's evaluator-owned async driver, bounded active/pending
  slots, `NetJob` wait/cancel and `receive_any` are prior art, but HTTP-only and
  do not execute XSH code.

The next gate needs a minimal generic producer contract before any lane
workaround: readiness over owned portable handles (no raw fds), move-only
ownership that never crosses workers, cooperative cancellation/deadlines that
reach paused waits, bounded backpressure with typed WouldBlock instead of an
unbounded queue, and distinct failure paths with partial-write progress or
resumable buffering plus deterministic close/drop cleanup. The full contract
is in `FEEDBACK.md` under XNATS-7; no speculative API or production
architecture change is made in this slice.

Deterministic native coverage added here is `tests/concurrency_test.xsh` and
`probes/probe_poll_contract.xsh`: a bounded self-contained loopback probe of
the per-handle zero-timeout poll contract, plus `par-map` shared-listener
accept fan-in and owner-driven work-list queue regressions. They use bounded
retry loops and identity/ordering assertions instead of wall-clock thresholds,
so native CI does not depend on host socket-buffer sizes or scheduler timing.
The existing Go blocked-reader check remains the observed stalled-peer
evidence; a timing-based native stall test is intentionally omitted.

## Broker workload

With the admitted XSH pair on PATH, set XSH_PREPARED_CACHE=off and
XSH_MODULE_PATH empty. In the oracle directory, run
`go test -run '^$' -bench Broker -benchtime=1x -count=5`.
For paired runs alternate individual samples with XNATS_SOURCE set
to the absolute path of the comparison server. The pinned Go client
checks subject, payload, order and delivery count on one connection.
Each fresh broker sees one idle second or a burst of 256 or 2,048
32-byte messages. CPU, peak RSS and context switches cover the broker
process including startup. Throughput covers the burst through receipt.
Client allocations do not measure interpreter allocations.

The broker now sleeps for the existing two milliseconds only after
an entire round without an accepted connection or received data. This
trades up to one poll interval of extra wakeup latency for lower idle CPU.
The loop owns its sockets directly. It does not dispatch queue work
through par-map or serialize replies on a shared descriptor.

The [worker-retention release](https://github.com/laputa-systems/xsh/releases/tag/release-e9147045ad03a970245e06cf74fdf324ac56f8fe)
passed all 51 broker and client tests. To compare it with the original
`8a71ca7d` pair, keep the server source fixed at `8f9a911`, leave
XNATS_SOURCE unset and alternate the two verified bin directories first
on PATH for five pairs of single samples. Idle CPU and burst CPU ranges
overlapped. The two burst sizes moved in opposite directions on throughput.
These releases contain other changes as well. There is no demonstrated
benefit for the current loop from [XSH #925](https://github.com/laputa-systems/xsh/pull/925).
Revisit if a real parallel work queue or shared writer enters this path.
