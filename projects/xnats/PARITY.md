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
| UNSUB | yes | done | Python raw-socket UNSUB test; `broker.drop_sub` |
| Wildcards `*` / `>` | yes | done | `wildcard_delivery`; Python `bar.*` + `>` test |
| Queue groups (one delivery per group) | yes | partial | Native tests and `oracle/TestOfficialClient` exercise one publication, two members and one ordinary subscriber. Selection always chooses the first matching member; fairness is unproved. |
| Binary payloads | yes | done | `binary_payload`; `frame_test::binary_payload_preserved` |
| Incremental bounded parsing (split frames) | yes | done | `frame_test::incomplete_*`, `two_frames_in_one_buffer` |
| Malformed input handling (bad size, oversized, missing CRLF) | yes | done | `frame_test::bad_size_*`, `oversized_*`, `payload_without_crlf_*`; integration test |
| Owned connection lifecycle (EOF → drop subs) | yes | done | poll loop `remove_conn`; `drop_subs_for` |
| Slow-consumer isolation / per-conn outbox | no (L2) | excluded | — |
| Headers (HPUB/HMSG) | no (L2) | excluded | parser rejects by kind fallthrough? No: HPUB/HMSG parsed but not dispatched (documented in FEEDBACK) |
| Auth / TLS | no (L2) | excluded | INFO advertises `auth_required:false` |
| Reconnect / backoff | no (L2) | excluded | client is single-shot |
| JetStream | no | excluded (N4) | — |
| Clustering / federation | no | excluded | — |
| MQTT | no | excluded | — |
| Throughput 100k msg/s | L3 target | not met | smoke: ~10.4k msg/s single connection (see README) |

Notes:

- `oracle/TestOfficialClient` ran against nats.go commit
  `c1987b6bbd3945da51644f0e176c154b605d4bad`, Go 1.27.5 darwin/arm64,
  with offline module resolution and the dependency checksums in `oracle/go.sum`.
  From `oracle`, run `GOPROXY=off go test -v` with the admitted `xsh` in PATH.
  It covers handshake, binary publish, ordinary subscription and one queue
  delivery plus binary request/reply using a second client connection. The
  queue check allows either member to receive the message and requires
  exactly one pending delivery after the flush. Queue fairness and slow
  consumer isolation remain unproved.

- `client.request` currently subscribes to a fresh inbox and waits for the
  next MSG on that connection; a responder on another connection is required
  for a full request/reply cycle (covered by the integration test, which
  drives both sides explicitly).
- HPUB/HMSG frames parse as frames but `handle_client_frame` returns
  `-ERR unknown protocol op` and closes the connection. That is an explicit
  diagnostic, not a silent success.
