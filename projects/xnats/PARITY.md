# Parity ledger — xnats (L1)

Denominator frozen at L1 (2026-12-20). Goldens: nats-server
`99d56b4888e14d33fa42bae3cf9cc3e81607291f`, nats.go
`c1987b6bbd3945da51644f0e176c154b605d4bad` (see `reference.lock.json`).
Spec: https://docs.nats.io/reference/reference-protocols/nats-protocol

| Feature | Required at L1 | Status | Evidence |
|---|---|---|---|
| INFO on connect | yes | done | `integration_test::handshake_and_ping`; Python raw-socket INFO capture |
| CONNECT options (`echo`, `verbose`, `pedantic`; malformed → close) | yes | done, with the refusals in [Protocol answers](#protocol-answers) | `options_test`; `integration_test::bad_input_closes_only_its_own_connection`, `options_and_subjects_answer_as_nats_server_does`; oracle `TestSameBytes`, `TestBothRefuse` |
| PING / PONG | yes | done | `handshake_and_ping`; `frame_test::ping_frame` |
| PUB / SUB / MSG delivery | yes | done | `pub_sub_delivery`; Python cross-connection test |
| Request/reply via `_INBOX` | yes | done | `request_reply` (responder + reply) |
| UNSUB | yes | done | `UNSUB sid` and bounded `UNSUB sid max_msgs` absolute delivery limits matching Go `parseSize`/`processUnsub` (`broker.unsub`, delivery cleanup in `broker.select_deliveries`); `broker_test::unsub_*`, `repeated_unsub_replaces_absolute_limit`; `integration_test::unsub_max_msgs_*`, `plain_unsub_removes_subscriber`; oracle `checkAutoUnsubscribe`; Python raw-socket UNSUB test |
| Wildcards `*` / `>` | yes | done | `wildcard_delivery`; Python `bar.*` + `>` test |
| Queue groups (one delivery per group) | yes | done | Least recently selected matching member per group (`broker_test::queue_group_round_robin_fairness`, `queue_groups_and_plain_subscribers_fanout`, `queue_group_shares_matching_wildcard_filters`); wire-level fairness, fanout and multiple groups (`integration_test::queue_group_rotates_fairly`, `queue_groups_fanout_to_competing_subscribers`); member removal (`broker_test::unsub_removes_member_and_preserves_rotation`, `connection_removal_only_drops_its_subscriptions`; `integration_test::queue_group_unsub_removes_member`, `queue_group_disconnect_removes_member`); one delivery on a single publication also covered by `TestOfficialClient` in [interop_test.go](oracle/interop_test.go). |
| Binary payloads | yes | done | `binary_payload`; `frame_test::binary_payload_preserved` |
| Incremental bounded parsing (split frames) | yes | done | `frame_test::incomplete_*`, `two_frames_in_one_buffer`, `an_incomplete_frame_has_a_bounded_length`; `integration_test::full_payloads_may_be_pipelined` |
| Malformed input handling (bad size, oversized, missing CRLF) | yes | done | `frame_test::bad_size_*`, `oversized_*`, `payload_without_crlf_*`; 51 bad lines in `integration_test::bad_input_closes_only_its_own_connection`, each followed by a check that another client is still served |
| Owned connection lifecycle (EOF → drop subs) | yes | done | poll loop `remove_conn`; `drop_subs_for` |
| Slow-consumer isolation, bounded queue per peer | no (L2) | done, with one undocumented dependency | [Slow consumers](#slow-consumers); `oracle/slow_consumer_test.go` on nats-server and xnats; `outbox_test`; `integration_test::message_limit_drops_only_the_peer_that_stops_reading` |
| Headers (HPUB/HMSG), no-responders 503 | no (L2) | done | [Headers](#headers); `oracle/headers_test.go`; `frame_test::a_header_frame_keeps_its_parts_apart`; `session_test::header_blocks` |
| Auth / TLS | no (L2) | excluded | INFO advertises `auth_required:false` |
| Reconnect, resubscription, bounded buffer, request timeout, drain | no (L2) | done for one server address | [Client sessions](#client-sessions); `oracle/session_test.go`, `oracle/session_edge_test.go`; `session_test` |
| JetStream | no | excluded (N4) | — |
| Clustering / federation | no | excluded | — |
| MQTT | no | excluded | — |
| Throughput 100k msg/s | L3 target | not met | 6,000 to 10,000 msg/s one to one, see [Load](#load) |

Notes:

- `TestOfficialClient` in [interop_test.go](oracle/interop_test.go) ran against nats.go commit
  `c1987b6bbd3945da51644f0e176c154b605d4bad`, Go 1.27.5 darwin/arm64 and linux/amd64,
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
  The blocked-reader probe uses a 256 KiB receive buffer and stops reading after
  PONG. With the earlier 4 KiB buffer the check could not pass on Linux: the
  broker disconnected after two seconds, but the kernel sent the bytes it had
  queued at about 40 KB/s, past the test's deadline. The healthy subscriber received 96 ordered 128 KiB payloads while the
  stalled connection closed after a partial stream. The broker runs with a
  4 MiB limit for this check, see [Slow consumers](#slow-consumers). Native `clear_partial_frame_after_delivery` verifies the next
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
  message, then removes the subscription and its turn; unknown
  or already-removed sids are ignored. The token accepts 1–9 decimal digits
  like the Go server's `parseSize`.

- `client.request` currently subscribes to a fresh inbox and waits for the
  next MSG on that connection; a responder on another connection is required
  for a full request/reply cycle (covered by the integration test, which
  drives both sides explicitly).
- `client.ping` keeps messages that arrive before the PONG, up to 8 MiB, and
  `client.next_msg` returns them in order. Both answer the server's PING and
  fail with its text on `-ERR`. Before this they parsed the same bytes again
  after a PONG or lost the message, which no test had tried
  (`ping_keeps_messages_that_arrive_before_pong`,
  `next_msg_passes_over_a_buffered_pong`, `client_reports_a_server_error`).

## Protocol answers

`oracle/protocol_test.go` sends the same bytes to the pinned nats-server and to
xnats. `TestSameBytes` has 46 inputs for which both must send the same bytes and
keep or close the connection alike. They cover the defaults (`verbose`,
`pedantic` and `echo` are on until a CONNECT turns them off), a second CONNECT,
invalid subjects, operations in lower case, tabs, sizes, and two full payloads
in a row. `TestBothRefuse` has more inputs that make both close; xnats gives a
reason where nats-server often gives none. The broker before these fixes fails
both, and stops at a bare `CONNECT`.

nats-server goes on in these cases and xnats closes the connection
(`TestOnlyXnatsRefuses`):

- a CR inside a line
- a header line or CONNECT that is not valid UTF-8, and an unpaired surrogate
  escape in CONNECT
- a CONNECT field given twice, and `import` or `export`, which are for servers

These stay because XSH `Str` is UTF-8, `json.decode` refuses a doubled field, and
no client sends the others. A line that has no end yet is refused at 64 KiB, not
4 KiB. When several plain subscriptions match, nats-server serves them in no
fixed order and xnats in the order they were made. nats-server also
reserves some names for its own use, such as subjects under `_GR_.` and replies
under `_R_.`; xnats treats them like any other.

## Headers

`TestHeaderBytes` (27 inputs, and three more that only differ in that xnats
gives a reason), `TestNoRespondersBytes` (14) and `TestRandomSessions` (up to 60
sessions from a fixed seed) send the same bytes to both brokers and expect the
same answer. They cover both sizes, empty and binary parts, a total size at and
over the limit, a subscriber without headers, which gets the payload alone,
CONNECT that takes headers away again, sizes that do not fit, and the 503 for a
request that no subscription matches. `TestInfo` checks `headers` in INFO and
the second INFO after the first PONG. `TestClientHeaders` uses nats.go.

Like nats-server the broker does not look inside a header block, with one
difference: a `Nats-Trace-Dest` header starts message tracing there and means
nothing here.

`TestHeaderCodec` compares `src/headers.xsh` with `nats.DecodeHeadersMsg` on
2,512 blocks, of which nats.go takes 795. It writes 517 of those again with both
encoders and compares names, values and length. A codec changed to add one
character to each value fails it. A block that is not UTF-8, and a status cut inside a character, is
refused; nats.go takes both.

A broker changed to leave out one space in the 503 fails `TestNoRespondersBytes`.

## Client sessions

`src/session.xsh` is a client that reconnects. The Go tests give it and nats.go
the same events:

- `TestReconnectBytes`: what each sends to the second connection. Subscriptions
  come first, each limit reduced by what was delivered, then the messages
  published meanwhile, byte for byte apart from the order of subscriptions,
  which nats.go does not fix. Half a message from the first connection is
  dropped. The buffer refuses the next message once it holds its limit.
- `TestReconnectGivesUp`: the number of attempts, then `connection closed`.
- `TestBrokerRestart`: each client with each broker, killed and started again.
- `TestRequests`: an answer, nobody there, a timeout, and a late answer that must
  not reach the next request or the subscriber.
- `TestDrain`: 200 jobs for a queue group while one member drains; each is
  delivered once, and its answers arrive before it closes.
- `TestRefusals`: the words for what each refuses.
- `TestMaxPayload`, `TestInfoChanges`: with nats-server set to 1,000 and to
  4,000,000 bytes, a message of the limit arrives and one byte more is refused. A
  later INFO replaces the limits.
- `TestBufferIsSentOnce`: a connection that ends while it is given the buffer. The
  buffer is not sent to the next one, because the server may have had part of it.
- `TestFlushOfALostMessage`: a connection that ends between PING and PONG. The
  flush fails at once.
- `TestRefusedRequest`: a refused first request, then a new subscription, and a
  message that was waiting to be read.
- `TestEndBehindUnread`: a connection that ended behind 500,000 unread bytes.
  What is published then goes to the next connection.
- `TestSilentServer`: a server that accepts and says nothing. Each attempt ends
  after two seconds.
- `TestManyKept`: 1,000 and then 16,000 messages that wait during a flush, all in
  order. The time for each stays the same, about 0.2 ms with the driver.

The client before these fixes fails each of the last eight.

Defaults are those of nats.go: 2 s between attempts, 60 attempts, 8 MiB. What
differs: XSH has no background tasks, so only calls that wait reconnect
(`next_message`, `flush`, `request`), and a client that only publishes has to
call `flush`. An attempt to reconnect runs inside such a call and may take two
seconds for the connection and two for the handshake, so the call can go over
its own timeout by that much. `drain` returns when it is done or out of time and
may be called again; nats.go answers the second call at once. `ok` of `flush`
speaks for the connection that is there: a message sent before a loss that
the session had already noticed may be gone, as with nats.go.

Limits of its own: a message to this client may be up to 8 MiB
(`client.MAX_DELIVERY`), above which nats-server warns about its setting. A larger one
ends the connection, where nats.go takes it. 64 MiB of messages are kept while a call waits for
something else, and later ones are counted in `dropped`. A call that sends reads at most
1 MiB ahead, and none while 1 MiB is kept. An end of the connection behind more
than that is noticed later, and what is published until then is lost.

There is one server address, no jitter, no server list from INFO,
and no PING of its own to find a dead connection. A drain is one call, where
nats.go drains in the background. `src/client.xsh` stays the plain client below it.

## Slow consumers

Each peer has its own queue (`src/outbox.xsh`). The broker never waits for a
peer to read: it offers queued bytes with a zero timeout, keeps what the host
did not take, and turns to the next peer. One turn makes at most 16 send calls
of at most 256 KiB for one peer.

| Case | nats-server | xnats |
|---|---|---|
| Pending bytes over `max_pending` (64 MiB default) | connection closed | same limit and default, `--max-pending`; one more send is tried first |
| Peer takes no bytes for `write_deadline` (10 s default) | connection closed | same default, `--write-deadline-ms`; any progress restarts the clock, while nats-server times each write |
| Pending messages | no limit | `--max-pending-messages`, 524,288 by default. A block of up to 4 MiB counts all its messages until it is out |
| Queued bytes at the drop | discarded | discarded |
| Publisher faster than its subscribers | delayed at 75% of the limit | not delayed |
| Report | log line | one line on stderr; a closed or full stderr does not stop the broker |

A message queued for a peer that is then dropped is lost, also for a queue
group member. Both servers deliver at most once.

`oracle/slow_consumer_test.go` runs each check against the pinned nats-server
and against xnats with the same limits:

- `TestHealthyPeersWhileOneIsStalled`: 320 messages of 64 KiB on a 6 ms
  schedule, first without and then with a stalled peer. A plain subscriber gets
  each message once and in order, a two-member queue group gets each once, and
  no delivery is more than 500 ms late. The stalled peer gets an exact prefix
  of its stream and is closed, with one report. Latency counts from the
  scheduled time. A publisher that waits for each PONG hides the stall.
- `TestStalledPeerThatReadsAgain`: a peer that stops below its limit and then
  reads gets all 16,782,854 bytes in order.
- `TestWriteDeadline`: with a one second deadline the peer is dropped, after
  1.00 s by nats-server and 1.16 s by xnats.

Latency in ms on a shared 4-core x86_64 VM, one run, so only indicative:

| | p50 | p99 | max |
|---|---:|---:|---:|
| nats-server, one stalled peer | 1.3 | 3.9 | 4.5 |
| xnats, no stalled peer | 2.3 | 4.1 | 4.1 |
| xnats, one stalled peer | 2.4 | 4.1 | 7.4 |
| xnats before the queues, one stalled peer | 1,231 | 1,984 | 2,002 |

Two controls fail as they should. The broker at `44b6098`, run with
`XNATS_SOURCE=<its server.xsh> XNATS_NO_LIMITS=1`, fails all three checks.
A broker changed to treat a partial send as nothing sent delivers wrong bytes.
It fails `TestStalledPeerThatReadsAgain` and `TestWriteDeadline` each time, and
`TestHealthyPeersWhileOneIsStalled` in one of two runs, because there the peer
is closed before or after the first repeated bytes.

`go test -run '^$' -bench StalledPeer -benchtime=1x` publishes 16,384 messages
of 1 KiB. With a stalled peer the xnats rate went from 3,165 to 3,048 messages
a second between the first and the last quarter, while the queue grew past
10 MiB. Without one it was 3,787 and 3,765. nats-server handled 268,000 to
520,000.

The dependency: `TcpConnection.send` reports how much of a timed-out send went
out only in the text of its error, `send: sent N of M bytes`, which no document
promises. `outbox.sent_prefix` accepts that exact wording and the exact length.
For anything else the broker closes the connection, so a release that changes
the text would make xnats drop peers early, not send wrong bytes.
`outbox_test::a_timed_out_send_reports_exactly_what_the_peer_gets` would fail
on such a release. `integration_test::a_send_count_that_cannot_be_read_closes_the_peer`
runs a broker that looks for other words: it closes the stalled peer after an
exact prefix and serves the rest. A broker changed to go on instead fails it.
See XNATS-7 in `FEEDBACK.md`.

Not covered: TLS connections, more than one stalled peer at a time, and
fairness among many busy publishers.

## Load

`go test -run '^$' -bench Load -benchtime=1x` in `oracle` drives nats-server and
then xnats with one nats.go program over loopback, each client on its own
connection. A burst of 8,000 messages of 128 bytes gives the rate and the
processor time; 2,000 more, one each 2.5 ms, give the latency. That counts from the
time a message was due and the publisher waits for no answer. Before that it
counted from the send and waited for a PONG after each message, which hid a stall: a
broker that stops for 400 ms every two seconds showed a p99 of 5.7 ms then and shows
435 ms now. The latencies published here before are withdrawn. Every payload,
its order and the number of deliveries are checked. A broker changed to lose
one message of 10,000 fails it.

One run on a shared 4-core x86_64 VM on 2026-12-23. The machine was busy with other
work (load average 14), which also delays the publisher and shows in the
nats-server rows, so all of this is indicative only. The rate counts published messages.

| | msg/s | broker CPU per msg | p50 | p99 | max | peak RSS |
|---|---:|---:|---:|---:|---:|---:|
| one to one, nats-server | 467,651 | 1.2 us | 721 us | 4,291 us | 6,952 us | 18.8 MiB |
| one to one, xnats | 6,163 | 109 us | 2,435 us | 6,205 us | 9,172 us | 28.7 MiB |
| 8 subscribers, nats-server | 45,874 | 6.43 us | 811 us | 5,407 us | 7,139 us | 22.0 MiB |
| 8 subscribers, xnats | 2,542 | 366 us | 3,254 us | 8,671 us | 13,539 us | 30.0 MiB |
| queue of 4, nats-server | 241,222 | 1.71 us | 745 us | 4,313 us | 7,354 us | 19.3 MiB |
| queue of 4, xnats | 7,802 | 111 us | 2,576 us | 7,716 us | 11,919 us | 28.7 MiB |
| 4 plain and 2 queues of 4, nats-server | 43,265 | 4.06 us | 829 us | 5,116 us | 10,114 us | 21.9 MiB |
| 4 plain and 2 queues of 4, xnats | 2,346 | 403 us | 4,463 us | 19,915 us | 59,365 us | 29.1 MiB |

On 2026-12-22 the broker went from 177, 607, 267 and 821 us per message to 101, 368,
130 and 341, one run each and the first on a busier machine. It now remembers the matches of eight subjects and no
longer builds a text key for each subscription and message. `fixtures/route.xsh`
went from 1.28 M to 0.89 M instructions a message.

What limits it now:

- **Processor time in the interpreter.** No single operation dominates.
  Callgrind counts, for one 128-byte message and one subscriber: reading the
  frame about 236,000 instructions, of which the header line takes 86,000;
  choosing the subscription 125,000; queueing 101,000; encoding 42,000. (Each
  count was taken with about 11,000 for the measuring loop removed.) A
  `Bytes.find`, `Str.split` or slice is 5,000 to 7,000 of that and reading one
  byte in a loop, with the arithmetic for a digit, about 11,000. `xsht profile` spreads the time in the same way:
  `deliver`, `read_frames` and `handle_client_frame`, which mostly rebuild
  records, take as much as parsing.
- **Latency is the 2 ms sleep.** Without readiness the broker cannot know when
  bytes arrive. See XNATS-7 for what that costs with idle connections.

## Next gate (L2) — readiness

The broker still probes each connection in turn and sleeps two milliseconds
when a round did nothing. The survey below was made before the queues existed.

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
reach paused waits, a documented count of the bytes a timed-out send
wrote, and distinct failure paths with deterministic close/drop cleanup. The full contract
is in `FEEDBACK.md` under XNATS-7; no speculative API or production
architecture change is made in this slice.

`tests/concurrency_test.xsh` checks idle zero-timeout accept and receive,
then polls for data and EOF with a two-second deadline per event. It tests shared-listener
accepts by bounded workers and owner-driven queue ordering.
The stalled-peer timing is checked in Go only.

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
