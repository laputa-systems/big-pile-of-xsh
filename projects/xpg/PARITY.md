# xpg parity ledger

Frozen at L0/L1 plus the bounded L2 extended-query slice, 2026-12-20. Typed
prepared statements and portals added 2026-12-22. Pins in
`reference.lock.json`. The 16.16 run covered startup, simple queries, NULL and syntax-error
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
| SCRAM-SHA-256 | NOT IMPLEMENTED | No PBKDF2 primitive in XSH (FEEDBACK) |
| TLS (`SSLRequest`) | NOT IMPLEMENTED | No TLS-client API on `TcpConnection` (server-side `tls_accept` only) |
| Transactions (BEGIN/COMMIT/ROLLBACK control) | NOT IMPLEMENTED | BEGIN and ROLLBACK exercised via simple SQL, no transaction API |
| COPY, notices-as-events, pooling | NOT IMPLEMENTED | L2/L3 |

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

## Prepared statements, typed values and portals (2026-12-22)

`reference/typed_steps.json` holds 166 steps: statements to prepare, values to
bind, portals to open, read and close, statements that fail and requests to cancel. The pgx test
`TestTypedTranscript` runs them with pgproto3 messages and pgtype codecs and
stores a transcript in the table `xpg_transcript` of the disposable server.
`tests/typed_check.xsh` runs the same steps and compares line by line. A line
holds a parameter type list, a column (name, type, size, modifier, format), a
row, a command tag, a suspension, an error with its eleven fields, or the
transaction status. A `RAISE` step sets all of those fields, and a domain and
a dropped table set the data type and hint in ordinary use. The transcript has
2,393 lines, all equal on Linux x86_64
with PostgreSQL 20devel at the locked revision.

The steps cover:

- each type at its limits, all NULL, empty text and bytea, negative zero, the
  smallest subnormal, NaN and infinities;
- 15 single numerics plus a 1,000-row series with powers of ten from -20 to
  20, a 131,072-digit integer and a 16,383-digit fraction. The series also
  returns `n::text`, so the server confirms the decimal text and scale;
- errors at Parse (42601, 42703, 42883, 42P05), Bind (34000, 42P03, 26000)
  and Execute (22003, 22012, 22001, 23502, 23505, 23514, 0A000, 25P02), with
  more steps on the same connection after each;
- two portals read in turn, a portal closed twice, read after its end, after
  Close and after COMMIT, a failed transaction (25P02) and a savepoint;
- date, timestamp and timestamptz at both ends of their range, at both
  infinities, at -1 and at 1970, each with the server's text, and 400 dates from
  1601 on. One day after the last date fails on the server (22008);
- float4 at its limits, with rounding, negative zero, NaN and infinities;
- uuid, json and jsonb, with JSON null next to SQL NULL, and invalid JSON;
- one array of each of the 16 element types with NULL elements, empty arrays,
  arrays of only NULL, and one of 3,000 elements;
- a cancel in and outside a transaction (57014), and the next requests.

pgx takes each array apart and its elements go through the same pgx codecs
as single values. The sizes and scales of numerics are read from the header.

pgx drops nothing on an error, but this client returns the error alone, so
the oracle leaves out rows that came before one. A NaN keeps no payload bits.

XSH-only checks on the same server: wrong parameter count, type or range,
NUL in text, unsupported column type, row limits, a portal outside a
transaction, COPY in both directions through `execute`, `query` and
`query_params` (also into a view, where the server fails after it has asked for
data), a portal whose name was bound again, an 80 MB reply over the 64 MiB
guard, a single message over 16 MiB, a connection that the server ends, and
databases encoded as LATIN1 and SQL_ASCII, values outside the
range of date, timestamp and float4, malformed UUIDs, arrays of two dimensions
or with a lower bound of 0, replies over 64 MiB through `query_all` in one
and in two statements, a lower `max_reply`, a cancel through a portal and by
time limit, with a wrong key and with no request running. After each one the next answers
must belong to the next questions, except where the connection has ended.

`tests/replay_test.xsh` plays canned replies for cases that the server does not
give on request: error text that is not UTF-8, an error body that does not
parse, an unknown message, a bad length or status, a FATAL error, a column in
text format, a suspension before the row limit, a message header in two parts,
rows without RowDescription or CommandComplete, and a cancel that comes due while
the reply keeps coming. `typed_check.xsh` cancels a 40 MB
reply of the pinned server while its rows arrive.

## State after an error

Every request goes through `pg.exchange`. It reads through ReadyForQuery and
leaves the connection in step, or it closes the socket. The connection is
closed after `PgError.Io`, `Closed` and `Auth` and after a `Server` error of
severity FATAL or PANIC. `connect` asks for client_encoding UTF8. Bytes in an
error text that are still not UTF-8 become U+FFFD.

Differences from pgx, on purpose:

- COPY is refused. `COPY ... TO STDOUT` still runs on the server, and its data
  is dropped.
- A column in text format is refused by `execute`, `open_portal` and `fetch`.
- `PgError.Server` holds the untranslated severity when the server sends it.
- `fetch` describes the portal again and refuses other columns than the
  `Portal` holds. A new portal with the same name and equal columns is read
  without an error.

### Many rows

`TestManyRows` reads five columns (int4, int8, float8, numeric, text) through a
portal in steps of 1,000 and stores a digest of the text of all rows.
`tests/read_rows.xsh PORT ROWS digest` does the same. The digests are equal for
10,000 rows, which `postgres_check.xsh` repeats, and for 100,000.

Measured on a busy shared machine: 1.46 million instructions per row
(callgrind, 3,000 rows less 1,000), and peak RSS 32.1 MB for 10,000 rows and
32.1 MB for 100,000. The time goes to many small function calls (FB-20).
pgx was not measured.

### Report

`TestReport` lets the server alone write the report of `examples/report.xsh`
for 5,000 orders, and `postgres_check.xsh` compares the seven lines.

## L2 denominator (partial)

| Feature | Status | Evidence |
| --- | --- | --- |
| Bounded unnamed Parse/Bind/Describe portal/Execute/Sync with nullable text parameters | PASS (mock and pinned 20devel) | `extended_*` tests in `tests/integration.xsh` and `tests/row_test.xsh` |
| Named prepared statements, reuse and Close | PASS (pinned 20devel, pgx transcript) | `tests/typed_check.xsh` |
| Named portals, reading on after PortalSuspended, Close | PASS (pinned 20devel, pgx transcript) | `tests/typed_check.xsh`; only inside an open transaction |
| Binary parameters and results: bool, int2, int4, int8, float4, float8, text, varchar, bytea, numeric, date, timestamp, timestamptz, uuid, json, jsonb | PASS (pinned 20devel, pgx transcript) | `tests/typed_check.xsh`, `tests/typed_test.xsh` |
| One-dimensional arrays of those types | PASS (pinned 20devel, pgx transcript) | same; several dimensions and lower bounds other than 1 are refused |
| Limit on the whole reply of every request | PASS (pinned 20devel) | `reply_limits` in `tests/typed_check.xsh` |
| Cancel with the backend key, by time limit or from another process | PASS (pinned 20devel, pgx transcript) | `cancel` steps, `cancels` in `tests/typed_check.xsh` |
| Interval, time, enum, range, composite and other typed codecs | NOT IMPLEMENTED | `execute` and `open_portal` refuse such columns before sending |
| SCRAM-SHA-256 | BLOCKED (FB-8) | No PBKDF2, see below. The request is refused with `PgError.Auth` and the connection is closed |
| TLS | BLOCKED (FB-8) | No client handshake on a `TcpConnection`. Tests use trust authentication on loopback only |
| Transactions and rollback API | NOT IMPLEMENTED | BEGIN/ROLLBACK issued as simple SQL; status observed only |
| Notices as events, COPY in/out, pooling | NOT IMPLEMENTED | COPY is refused on every path and the connection stays usable |

### What SCRAM and TLS need

Checked on `fefd5975` with `xsht api`, and in the XSH source at `61527feae`.

| SCRAM-SHA-256 step | XSH |
| --- | --- |
| Client nonce | `random.secure_bytes` |
| HMAC-SHA-256 and SHA-256 | `crypto.hmac_sha256`, `Bytes.sha256` |
| Check of the server signature | `crypto.hmac_sha256_verify`, constant time |
| XOR of proof and key, base64 | `Int.word_xor` on four words, `Str.base64_decode` |
| Salted password (PBKDF2) | missing |
| SASLprep of a password outside ASCII | missing. Such a password could be refused |

The missing piece is one function,
`crypto.pbkdf2_hmac_sha256(password: Bytes, salt: Bytes, iterations: Int, length: Int) -> Result[Bytes, Error]`.
A loop over `crypto.hmac_sha256` would give the same bytes, but it would be
cryptography written in this lane without a review, so it was not done.

For TLS the server side exists as `TcpConnection.tls_accept`, and the HTTP client
has certificate checks. The missing piece is
`TcpConnection.tls_connect(server_name: Str, roots: Path = default, timeout: Duration = default)`
on a connection whose `SSLRequest` the server has accepted. Channel binding
(SCRAM-SHA-256-PLUS) would also need the hash of the server certificate.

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
- 2026-12-22 (review): errors keep the connection in step or close it. No
  denominator change.
- 2026-12-22 (L2 slice): named prepared statements, binary values for nine
  types and named portals with Close moved from excluded to covered.
- 2026-12-22 (L2 slice): seven more types, arrays, cancellation and a limit on
  every reply moved from excluded to covered.
