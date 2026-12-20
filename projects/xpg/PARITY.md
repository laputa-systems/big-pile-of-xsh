# xpg parity ledger

Frozen at L0/L1 plus the bounded L2 extended-query slice, 2026-12-20. Pins in `reference.lock.json`.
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
| Extended query protocol beyond the bounded unnamed text slice above | NOT IMPLEMENTED | Named/prepared statements, portal resume/Close and binary formats; see L2 denominator |
| Binary result formats | NOT IMPLEMENTED | Text only in L1 |
| Transactions (BEGIN/COMMIT/ROLLBACK control) | NOT IMPLEMENTED | BEGIN and ROLLBACK exercised via simple SQL, no transaction API |
| COPY, notices-as-events, cancellation, pooling | NOT IMPLEMENTED | L2/L3 |

## Bounded extended-query slice (2026-12-20)

`pg.query_params` implements one unnamed extended-query exchange:
Parse (zero parameter type OIDs, server-inferred), Bind (text formats,
nullable UTF-8 text parameters), Describe portal, Execute with a
`1..MAX_EXTENDED_ROWS` row bound, and Sync. Parse and Bind reject embedded NULs and bodies over 16 MiB before sending. A PortalSuspended reply
returns `suspended: true` with the partial rows and no command tag;
Sync completes to ReadyForQuery. ErrorResponse drains through
ReadyForQuery before `PgError.Server` is returned.

Native mock evidence (`tests/integration.xsh`, `tests/row_test.xsh`):

- `extended_message_encoding` checks exact Parse/Bind/Describe/Execute/Sync bytes, NULL `-1` length and signed Int32 bounds.
- `extended_bound_quotes` binds single/double quotes, UTF-8 and SQL-like text literally.
- `extended_null_and_empty_parameters` distinguishes NULL, empty text and multiple parameters.
- `extended_typed_error_then_reuse` gets SQLSTATE 22P02 for an invalid int4 text parameter and reuses the connection for typed and text extended queries plus a simple query.
- `extended_parse_error_then_reuse` drains a Parse-time 42601 and reuses the connection.
- `extended_bounded_execute_suspends_and_recovers` observes PortalSuspended at `max_rows`, then a complete Execute and simple query after Sync.
- `extended_max_rows_guard` rejects `0` and over-limit row bounds before I/O.

`tests/postgres_check.xsh` and
`reference/postgres_test.go::TestExtendedParameterBinding` now also
cover bound quotes, NULL/empty text, typed 22P02 error then reuse, and
the bounded portal check against the pinned server. PostgreSQL 20devel
and the mock both suspend a five-row query at limits two and five.
A limit of six yields CommandComplete with the SELECT 5 tag.
The pgx comparison covers bound values and reuse after a type error.

## L2 denominator (partial)

| Feature | Status | Evidence |
| --- | --- | --- |
| Bounded unnamed Parse/Bind/Describe portal/Execute/Sync with nullable text parameters | PASS (mock and pinned 20devel) | `extended_*` tests in `tests/integration.xsh` and `tests/row_test.xsh` |
| Named/prepared statements and statement reuse | NOT IMPLEMENTED | Unnamed statement/portal only; Parse always sends an empty name |
| Resumable portals after PortalSuspended and Close | NOT IMPLEMENTED | `suspended` is reported after Sync; no resume or Close message |
| Binary parameter or result formats | NOT IMPLEMENTED | Bind sends text format codes only; RowDescription tests assert text |
| Arrays, date/time/numeric/UUID/JSON typed codecs | NOT IMPLEMENTED | Text converters cover int/bool/float only |
| Transactions and rollback API | NOT IMPLEMENTED | BEGIN/ROLLBACK issued as simple SQL; status observed only |
| Notices as events, cancellation, COPY in/out, pooling | NOT IMPLEMENTED | L2/L3 |

Each remaining item needs an explicit disposition before being marked
done; none is silently claimed.

## Denominator changes

- 2026-12-20 (L0): frozen L1 as above after probing XSH socket
  and binary APIs. Real-server comparison was initially deferred.
- 2026-12-20 (L1): `error_then_recover` required draining the
  post-error `ReadyForQuery`; this was a client bug found by
  the mock, fixed in `pg.xsh::query`. No denominator change.
- 2026-12-20 (L2 slice): bounded unnamed extended query with
  nullable text parameter binding (Parse, Bind, Describe portal,
  Execute with `max_rows`, Sync), PortalSuspended reporting and
  ReadyForQuery error recovery. Named/prepared statements, portal
  resume/Close, binary formats and other L2 items remain excluded.
