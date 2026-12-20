# xpg — PostgreSQL native client (XSH)

Native XSH client for the PostgreSQL frontend/backend protocol
(version 3.0). L1 vertical slice: startup handshake (no
password), simple `Query`, text-format results, error
propagation, and clean `Terminate` — all against a mock backend
that speaks the wire protocol on loopback.

**Interoperability status:** simple query, NULL and error recovery
passed against disposable PostgreSQL 16.16 and pinned 20devel servers.
The 20devel run also matched pinned pgx on multiple command results,
UTF-8, empty text, NULL, transaction rollback and recovery. A bounded
unnamed extended-query slice with nullable text parameter binding is
implemented and covered by the mock suite; `tests/postgres_check.xsh`
and the pgx oracle also cover bound quotes, NULL, typed parameter
errors and connection reuse. See `PARITY.md`.

## Layout

| Path | Purpose |
| --- | --- |
| `src/pg.xsh` | Client library: wire codec, `connect`, `query`, `query_all`, `query_params`, `close`, typed text converters. |
| `src/mock_server.xsh` | Dev-only mock backend: canned synthetic replies, `AuthenticationOk` only, simple and bounded extended query, `SELECT auth_md5` sentinel that requests MD5. |
| `tests/integration.xsh` | Native protocol and mock-backed tests. |
| `tests/postgres_check.xsh` | Scoped real-server check against a disposable trust-authenticated server. |
| `xsht-config.ini` | `module_path = .` so `use src.pg` resolves from the lane root. |

## Transaction status

`PgConn.transaction_status` and the success value of `pg.status_char`
now use `pg.TransactionStatus`. Compare against `pg.Idle`,
`pg.InTransaction` or `pg.FailedTransaction` for wire bytes I, T or E.
On a server error, the caller still holds its pre-query snapshot.
Roll back an open transaction before continuing.

## Usage

```xsh
use src.pg

proc main(...argv: List[Str]) {
  let conn = pg.connect("127.0.0.1", 5432, "xpg", "postgres")?
  let outcome = pg.query(conn, "SELECT 1")?
  print $outcome.result.rows[0][0] ?? "null"
  let closed = pg.close(outcome.conn)?
}
```

`query` returns a `QueryOutcome {conn, result}`. The connection
is a record value: pass the returned `outcome.conn` onward, and
keep the `PgConn` returned by `close` if you need to observe the
`closed` flag. `PgError` is the only error family raised by the
library; transport failures are translated to `PgError.Io`.

For several statements, use `query_all` and read `BatchOutcome.results` in
statement order. Empty SQL returns an empty list. A server error discards
earlier results. The original connection record still has its pre-error
transaction status, so roll back a failed transaction before continuing.
`query` returns a protocol error for multiple results after execution.
This check cannot prevent statements from running.

## Bounded extended query

`query_params(conn, sql, params, max_rows)` sends one unnamed
Parse/Bind/Describe-portal/Execute/Sync round trip with nullable UTF-8
text parameters. `max_rows` must be `1..MAX_EXTENDED_ROWS`; reaching the
bound returns `ExtendedOutcome.suspended == true` with the rows received
so far, no command tag, and the connection ready after Sync. NULL binds
as a wire NULL and empty text binds as a zero-length value. All
parameters and result columns use text format; the unnamed statement and
portal are not reused or resumed. Server errors drain through
ReadyForQuery before `PgError.Server` is returned, so the connection is
usable for a following query or transaction rollback.
```xsh
let bound = pg.query_params(conn, "SELECT $1::text AS value", ["O'Brien"], 16)?
print $bound.result.rows[0][0] ?? "null"
let closed = pg.close(bound.conn)?
```

## What works (L1 plus bounded extended slice)

- Startup handshake with `user`/`database`, protocol 3.0.
- `AuthenticationOk` only. Cleartext / MD5 / SASL (SCRAM) /
  GSS / SSPI requests fail with `PgError.Auth`.
- Simple `Query` with `RowDescription`, `DataRow`,
  `CommandComplete`, `EmptyQueryResponse`, `ReadyForQuery`.
- Text-format values only: int (`text_to_int`), bool
  (`text_to_bool`), float (`text_to_float`); NULL is `null`.
- `ErrorResponse` propagation (`PgError.Server` with severity,
  SQLSTATE, message); the client drains the trailing
  `ReadyForQuery` so the connection stays usable after an error.
- Clean `Terminate` via `close`; a second close on the returned
  connection reports `PgError.Closed`.
- Bounded unnamed extended query with nullable text parameters
  (`query_params`): Parse, Bind, Describe portal, Execute with a row
  bound, Sync, PortalSuspended reporting, and ReadyForQuery recovery
  after errors.

## Deliberately not implemented

Named or prepared statements, portal close, resuming a suspended portal,
binary parameter or result formats, COPY, transactions beyond observing
`ReadyForQuery` status, TLS, SCRAM/cleartext/MD5 authentication,
connection pooling, cancellation. See `PARITY.md` for the frozen
denominator and `FEEDBACK.md` for XSH deficiencies found while
building the slice.

## Running

```sh
.tools/xsht check projects/xpg/src/pg.xsh projects/xpg/src/mock_server.xsh projects/xpg/tests/integration.xsh
cd projects/xpg && ../../.tools/xsht test
```

Use only the pinned `.tools/xsh` / `.tools/xsht`
(`release-8a71ca7db861e02176a6e5151621bd10395ed588`). No
network access, credentials, or production data are involved.
