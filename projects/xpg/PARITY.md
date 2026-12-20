# xpg parity ledger

Frozen at L0/L1, 2026-12-20. Pins in `reference.lock.json`.
PostgreSQL 16.16 and pinned 20devel real-server evidence covers startup, simple query,
NULL and syntax-error recovery only. Other evidence below is against
`src/mock_server.xsh`, which shares no code with `src/pg.xsh`.

## Real-server check

The same probe also passed on a clean macOS arm64 build of the locked
PostgreSQL source tip (20devel). Verify the codeload tar.gz hash, place
Bison 3.8 on PATH and run `./configure --prefix="$TMPDIR/pg-install" --without-icu --without-readline --without-zlib`, `make -j2` and `make install`.
Using only those binaries, create a disposable cluster with `initdb -D "$data" -A trust -U xpg --no-locale --encoding=UTF8`. Start with
`pg_ctl -D "$data" -l "$TMPDIR/server.log" -o "-c unix_socket_directories='' -h 127.0.0.1 -p $port" -w start`
on a free ephemeral loopback port. Run `xsh tests/postgres_check.xsh "$port"`
from this lane and always stop with `pg_ctl -D "$data" -m fast -w stop`.
Use an isolated host and synthetic inputs only.

On 2026-12-20 the locally cached `postgres:16-alpine` image with ID
`sha256:32d89e53fae4fdd5b1dfc4d5b3bab30ddc63bc11828467ac89f80e4fcb9ae585`
ran PostgreSQL 16.16 with a fresh disposable data directory and trust
authentication. The host port was bound to loopback and selected by Docker.
`xsh tests/postgres_check.xsh PORT` passed: `SELECT 1, NULL`, SQLSTATE
42601, and `SELECT 2` on the same connection. This is not the pinned
PostgreSQL tip; the rest of L1 remains unqualified against a real server.
To reproduce from the lane root with that cached image:

```sh
docker run -d --rm --name xpg-check -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_USER=xpg -e POSTGRES_DB=postgres -p 127.0.0.1::5432 postgres@sha256:32d89e53fae4fdd5b1dfc4d5b3bab30ddc63bc11828467ac89f80e4fcb9ae585
docker port xpg-check 5432/tcp
xsh tests/postgres_check.xsh PORT
docker stop xpg-check
```

Wait for the server to become ready before running the check. The startup
packet regression also runs in the ordinary `xsh ../../dev/test.xsh` suite.

## L1 denominator (implemented and tested)

| Feature | Status | Evidence |
| --- | --- | --- |
| Startup handshake (protocol 3.0, user/database) | PASS (mock) | `startup_handshake_and_select_1` |
| `AuthenticationOk` (no password) | PASS (mock) | all integration tests |
| Simple `Query` | PASS (mock) | all query tests |
| `RowDescription` parsing (name, Oid, sizes, format) | PASS (mock) | `typed_text_results`, `typed_float_bool_results` |
| `DataRow` text values + NULL | PASS (mock) | `null_row`, `multi_row_result` |
| Typed text conversion: int / bool / float | PASS (pure) | `text_to_int`/`text_to_bool`/`text_to_float` exercised in `typed_float_bool_results` |
| `CommandComplete` tag | PASS (mock) | `multi_row_result` (`SELECT 2`) |
| `ErrorResponse` → `PgError.Server` (severity, SQLSTATE, message) | PASS (mock) | `error_response_propagates` |
| Recovery after `ErrorResponse` (drain `ReadyForQuery`) | PASS (mock) | `error_then_recover` |
| `ReadyForQuery` transaction status | PASS (mock) | startup + post-query assertions |
| `Terminate` / clean close | PASS (mock) | every test; server exits on `X` |
| Double close → `PgError.Closed` | PASS (mock) | `double_close_fails` |
| `AuthenticationMD5` request → `PgError.Auth` | PASS (mock sentinel) | `auth_md5_rejected` |
| Connection refused → `PgError.Io` | PASS | `connect_to_closed_port_fails` |

## L1 denominator — explicitly excluded

| Feature | Status | Reason |
| --- | --- | --- |
| Cleartext / MD5 password auth | NOT IMPLEMENTED | `PgError.Auth` boundary; no password primitive needed for MD5 hash (see FEEDBACK) |
| SCRAM-SHA-256 | NOT IMPLEMENTED | No PBKDF2 / client TLS primitives in XSH (FEEDBACK) |
| TLS (`SSLRequest`) | NOT IMPLEMENTED | No TLS-client API on `TcpConnection` (server-side `tls_accept` only) |
| Extended query protocol | NOT IMPLEMENTED | L2 |
| Binary result formats | NOT IMPLEMENTED | Text only in L1 |
| Transactions (BEGIN/COMMIT/ROLLBACK control) | NOT IMPLEMENTED | Only passive `ReadyForQuery` status observation |
| COPY, notices-as-events, cancellation, pooling | NOT IMPLEMENTED | L2/L3 |

## L2 denominator (not started)

Parse/Bind/Execute/Sync, prepared statements, parameter binding
without interpolation, binary/text results, NULLs, arrays,
date/time/numeric/UUID/JSON, transactions + rollback, notices,
cancellation, COPY in/out, bounded streaming, minimal pooling
with health/reset semantics. Each needs an explicit disposition
before being marked done; none is silently claimed.

## Denominator changes

- 2026-12-20 (L0): frozen L1 as above after probing XSH socket
  and binary APIs. Real-server comparison was initially deferred.
- 2026-12-20 (L1): `error_then_recover` required draining the
  post-error `ReadyForQuery`; this was a client bug found by
  the mock, fixed in `pg.xsh::query`. No denominator change.
