# xnats — NATS Core broker and client in XSH

Native XSH implementation of the NATS Core protocol on loopback: INFO/CONNECT
handshake, PING/PONG, PUB/SUB, MSG delivery, request/reply via `_INBOX`,
UNSUB, wildcards, queue groups, message headers and binary payloads, and a client
that reconnects. Single-threaded poll
loop over owned `TcpConnection`s; no threads, channels, or shared mutable
state. See `docs/roadmap.md` (Initial lane 1 — xnats).

## Layout

| Path | Contents |
|---|---|
| `src/frame.xsh` | Pure incremental frame parser + encoders (bounded, split-safe) |
| `src/broker.xsh` | Broker state: wildcard matching, sub registry, connection list |
| `src/options.xsh` | Pure reader of the CONNECT options |
| `src/outbox.xsh` | Pure bounded outgoing queue for one peer: merge, partial sends, limits |
| `src/server.xsh` | Broker entry point (`cli main serve`) — poll loop, INFO, routing |
| `src/client.xsh` | Plain XSH client on one connection: connect, ping, subscribe, publish, request |
| `src/session.xsh` | Client that reconnects: resubscription, bounded buffer, request timeout, drain |
| `src/headers.xsh` | Reads and writes header blocks |
| `src/client_demo.xsh` | Client demo entry point (`cli main demo`) |
| `examples/builds.xsh` | Build events: `report` publishes them, `follow` prints them and a total for each repository |
| `probes/` | Compiler-checked L0 probes (recv timeout, accept poll, par-map state, cli main, loopback poll contract) |
| `tests/frame_test.xsh` | 21 pure parser/encoder tests (spec-derived vectors) |
| `tests/broker_test.xsh` | 22 pure routing tests: subjects, no echo, queue fairness, fanout, multiple groups, bounded UNSUB limits, UNSUB/connection removal |
| `tests/options_test.xsh` | 3 tests of the CONNECT options |
| `tests/outbox_test.xsh` | 7 tests of the queue and of the send progress it relies on |
| `tests/integration_test.xsh` | 31 tests on loopback: broker subprocess with the XSH client or raw bytes, and the client against scripted servers |
| `tests/session_test.xsh` | 12 tests of `src/session.xsh` against a broker that stops and starts and against a scripted server, of what INFO sets, and of header blocks |
| `tests/builds_test.xsh` | The build-event example with a broker, two followers and two reporters |
| `tests/concurrency_test.xsh` | 3 concurrency regressions: bounded loopback poll contract, shared-listener par-map accept, owner-driven work-list queue |

## Run

```sh
bin=$(dev/acquire)
export PATH="$bin:$PATH" XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off
xsh projects/xnats/src/server.xsh serve 127.0.0.1 0   # prints READY <port>
xsh projects/xnats/src/client_demo.xsh demo 127.0.0.1 <port>
```

Build events, with the follower in another shell. `--filter 'builds.*.failed'` shows only failures:

```sh
xsh projects/xnats/examples/builds.xsh follow 127.0.0.1 <port>
echo '{"repo":"xsh","job":"test","state":"passed","seconds":41}' |
    xsh projects/xnats/examples/builds.xsh report 127.0.0.1 <port> --finish
```

Options of `serve`: `--max-pending` (bytes, 67108864), `--max-pending-messages`
(524288) and `--write-deadline-ms` (10000). A peer over a limit is dropped with
one line on stderr.

Tests (from `projects/xnats`):

```sh
xsht check src/ tests/ probes/
xsht test
```

## L0 findings (see `FEEDBACK.md`)

- No task/channel primitive exists at this pin. `par-map` is the only parallel
  primitive, and captured `var` writes inside callbacks are compile errors.
  The broker is therefore one loop: `net.wait_ready` names the connections that have
  something to read or room to write, and calls with a zero timeout do the rest.
- `recv` distinguishes no-data (`Err` Timeout) from EOF (`Ok` empty), and `send_some`
  returns how many bytes were taken, so a slow peer never holds up the others.
- Use one entry point. An explicit call to `main()` can precede its implicit invocation.
- `process.spawn_duplex` + `read_stdout_line` is a working way to start a
  broker subprocess and learn its bound port; tests use it.

## Parity (L1)

See `PARITY.md`. Required at L1: handshake, PING/PONG, PUB/SUB, MSG,
request/reply, UNSUB (including bounded `UNSUB sid max_msgs`), wildcards,
binary payloads, malformed-input rejection.
Excluded: JetStream, clustering, MQTT and auth/TLS. Headers and reconnect came
later, see `PARITY.md`. Each peer has a bounded queue and the broker never waits for a
peer to read. A peer that falls too far behind is dropped, as nats-server does
([limits and comparison](PARITY.md#slow-consumers)).

## Interop evidence (2026-12-20)

- XSH client (`client_demo`) against official `nats-server`
  `99d56b4888e14d33fa42bae3cf9cc3e81607291f` (v2.16.0-dev): verifies the
  delivered subject `demo` and payload `hello`, then prints `PING ok`,
  `MSG received`, exit 0 (also verified against the XSH broker).
- Official nats.go client against XSH broker, including binary queue delivery, request/reply and `AutoUnsubscribe` absolute limits. See `oracle/` and `PARITY.md`.
- Raw-socket Python client against XSH broker: INFO, PONG, MSG delivery,
  wildcard, binary, UNSUB, malformed rejection — all observed.
- The same raw bytes to the pinned nats-server and to xnats, compared byte for
  byte: `oracle/protocol_test.go`, with the remaining differences in
  [PARITY.md](PARITY.md#protocol-answers).
- Native suite: 98 passed, 0 failed, including deterministic queue-group
  round-robin, fanout to plain subscribers, multiple independent groups,
  bounded UNSUB limits with already-delivered, repeated-request and queue
  cleanup cases, UNSUB/disconnect member removal, the bounded loopback poll
  contract, shared-listener par-map accept and owner-driven work-list queue
  (`tests/broker_test.xsh`, `tests/integration_test.xsh`,
  `tests/concurrency_test.xsh`).

## Benchmark

The comparison with nats-server is in [PARITY.md](PARITY.md#load): 6,000 to 10,000
messages a second from one publisher to one subscriber, where nats-server
handles several hundred thousand. `BenchmarkBroker` and `BenchmarkLoad` in `oracle/`
check every payload, its order and the number of deliveries.

The first smoke run, on 2026-12-20: single connection, Python publisher/subscriber, 2000 small messages on one
subject through the XSH broker: 2000/2000 deliveries in 0.192 s
(~10.4k msg/s end-to-end, poll-loop bound). This is a correctness smoke, not
a benchmark claim; L3 targets (100k msg/s) are not met by this design and are
recorded as such in `PARITY.md`. Its script is gone, because `BenchmarkBroker` does the
same on one connection and checks more.
