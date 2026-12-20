# xpg parity ledger

Frozen at L0/L1, 2026-12-20. Pins in `reference.lock.json`.
The 16.16 run covered startup, simple queries, NULL and syntax-error
recovery. The expanded tests below use the locked 20devel build and pgx.
The mock backend shares no code with the client.

## Real-server check

The expanded probe passed on a clean macOS arm64 build of the locked
PostgreSQL source tip (20devel). Verify the codeload tar.gz hash, place
Bison 3.8 on PATH and run `./configure --prefix="$TMPDIR/pg-install" --without-icu --without-readline --without-zlib` in the PostgreSQL source tree. Build with two jobs and run the PostgreSQL install target there.
Using only those binaries, create a disposable cluster with `initdb -D "$data" -A trust -U xpg --no-locale --encoding=UTF8`. Start with
`pg_ctl -D "$data" -l "$TMPDIR/server.log" -o "-c unix_socket_directories='' -h 127.0.0.1 -p $port" -w start`
on a free ephemeral loopback port. Run `xsh tests/postgres_check.xsh "$port"`
from this lane and always stop with `pg_ctl -D "$data" -m fast -w stop`.
Use an isolated host and synthetic inputs only.

For the independent pgx check, acquire the Go 1.27.5 module closure with
`go mod download` and `go mod verify` in `reference`. With the server still
running, use `GOTOOLCHAIN=local GOWORK=off GOPROXY=off go test -c -o "$TMPDIR/pgxoracle"`
and `env -i HOME="$TMPDIR" XPG_TEST_PORT="$port" "$TMPDIR/pgxoracle" -test.v`.
The pgconn simple-query path and XSH agreed on two distinct result sets,
column names and OIDs, UTF-8, NULL versus empty text, SQLSTATE 42601 and
22012, BEGIN and ROLLBACK statuses and the three-row recovery query. Only
pgx exposes the failed transaction status after an error. XSH validates the
status byte and returns only the server error.

On 2026-12-20 the locally cached `postgres:16-alpine` image with ID
`sha256:32d89e53fae4fdd5b1dfc4d5b3bab30ddc63bc11828467ac89f80e4fcb9ae585`
ran PostgreSQL 16.16 with a fresh disposable data directory and trust
authentication. The host port was bound to loopback and selected by Docker.
`xsh tests/postgres_check.xsh PORT` passed: `SELECT 1, NULL`, SQLSTATE
42601, and `SELECT 2` on the same connection. The expanded batch check has not been repeated on 16.16.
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
| Transactions (BEGIN/COMMIT/ROLLBACK control) | NOT IMPLEMENTED | BEGIN and ROLLBACK exercised via simple SQL, no transaction API |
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
