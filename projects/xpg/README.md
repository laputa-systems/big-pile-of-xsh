# xpg — PostgreSQL native client (XSH)

Native XSH client for the PostgreSQL frontend/backend protocol
(version 3.0): logins with SCRAM-SHA-256 and TLS, simple and prepared statements
with typed values, portals, transactions, COPY in both directions, notices,
cancellation, and a small pool.

**Interoperability status:** `dev/oracle xpg` builds the pinned PostgreSQL 20devel
and compares this client with pinned pgx on the same server. A first version also
passed on PostgreSQL 16.16. The native suite needs no server: a mock backend and
canned replies play that part. See `PARITY.md`.

## Layout

| Path | Purpose |
| --- | --- |
| `src/pg.xsh` | Client library: wire codec, `connect`, `query`, `query_all`, `query_params`, `close`, typed text converters. |
| `src/typed.xsh` | Named prepared statements, typed binary values and bounded portals, on top of `pg.xsh`. |
| `src/copy.xsh` | COPY in and out, a piece at a time. |
| `src/pool.xsh` | A pool of connections that are reset between users. |
| `src/main.xsh` | Command line: runs SQL and prints the rows as COPY would. |
| `src/mock_server.xsh` | Dev-only mock backend: canned synthetic replies, `AuthenticationOk` only, simple and bounded extended query, `SELECT auth_md5` sentinel that requests MD5. |
| `examples/report.xsh` | A small report over a temporary table, with a prepared statement and a portal. |
| `tests/integration.xsh` | Native protocol and mock-backed tests. |
| `tests/postgres_check.xsh` | Scoped real-server check against a disposable trust-authenticated server. |
| `tests/typed_check.xsh` | Runs `reference/typed_steps.json` and compares the transcript with pgx. `postgres_check.xsh` calls it. |
| `tests/copy_check.xsh` | Runs `reference/copy_steps.json` and compares the transcript with pgx. `postgres_check.xsh` calls it. |
| `tests/pool_check.xsh` | Reset, limit and dead connections of the pool on a real server. `postgres_check.xsh` calls it. |
| `tests/replay_test.xsh` | Checks with canned replies that errors leave the connection in step or closed. `replay_server.xsh` plays them. |
| `tests/typed_test.xsh` | Offline codec tests with byte values from the pinned server. |
| `tests/read_rows.xsh` | Reads many rows by portal and compares their digest with pgx. |
| `tests/cancel_sleep.xsh` | Cancels a request of the process that started it. |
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

## Prepared statements, typed values and portals

```xsh
use src.pg

use src.typed

proc main(...argv: List[Str]) {
  let conn = pg.connect("127.0.0.1", 5432, "xpg", "postgres")?
  let made = typed.prepare(conn, "half", "SELECT $1::numeric / 2 AS half, $2::text AS note")?
  let done = typed.execute(made.conn, made.statement, [typed.Numeric("12.50"), typed.SqlNull], 10)?
  for row in done.rows {
    match row[0] {
      typed.Numeric(text) => print $text
      else => print "no number"
    }
  }
  let closed = pg.close(done.conn)?
}
```

- `PgValue` holds one value: `SqlNull`, `Boolean`, `Int2`, `Int4`, `Int8`,
  `Float4`, `Float8`, `Text`, `Bytea`, `Numeric`, `Date`, `Timestamp`,
  `Timestamptz`, `Uuid`, `Json`, `Jsonb` or `Array`. `SqlNull` and an empty
  `Text`, `Bytea` or `Array` are different values. Both directions use binary
  format.
- `Date`, `Timestamp` and `Timestamptz` hold a `Moment`: `At(n)`, `Infinity` or
  `NegativeInfinity`. `n` counts days for a date and microseconds for the
  others, from 2000-01-01 00:00, for `Timestamptz` in UTC. `EPOCH_DAYS` is the
  number of days from 1970 to 2000. Numbers outside PostgreSQL's range are refused.
- `Float4` is rounded to the nearest float4. A number that would become
  infinite or zero is refused.
- `Uuid` is read in either case, with its four hyphens, and returned in lower case.
- `Json` and `Jsonb` hold text. The server checks it. jsonb comes back in the
  server's own spelling.
- `Array` holds the elements of a one-dimensional array of any type above, with
  `SqlNull` for a NULL element. An array with several dimensions, or one that does
  not start at 1, is refused when it is read.
- `Numeric` holds exact decimal text and keeps the scale (`1.500` stays
  `1.500`). It accepts digits with an optional sign and fraction, `NaN`,
  `Infinity` and `-Infinity`. It has no exponent form.
- A value must match the parameter type that the server reported. `Int4`
  is not widened to int8. `Text` also fits varchar.
- A statement with a column of another type, for example interval, can
  be prepared, but running it fails before anything is sent. A parameter of
  another type takes only `SqlNull`.
- `execute` returns at most `max_rows` rows (1 to 1024) and drops the rest.
  `open_portal`, `fetch` and `close_portal` read a larger result in steps.
  `suspended` is true when the limit ended the read, also if no row is left.
- A portal needs an open transaction, since a portal ends with one.
- An error holds no connection record, so call `refresh` to get the
  transaction status. See [After an error](#after-an-error).
  Rows that came before the error are dropped.
- One operation keeps at most 64 MiB of replies. See [Limits](#limits-and-cancellation).
- Do not use a `Portal` after its name was bound again. `fetch` refuses it
  when the columns differ, and otherwise reads the new portal.
- `PgError.Server` now also has the detail, hint, position, schema, table,
  column, data type and constraint fields, each null when the server sent none.

## Transactions, COPY and the pool

```xsh
use src.copy

use src.pg

proc load(conn: pg.PgConn, rows: Bytes) -> Result[pg.PgConn, pg.PgError] {
  let open = pg.begin(conn, isolation: .Serializable)?
  let started = copy.open_in(open, "COPY items FROM STDIN")?
  copy.write(started, rows)
  pg.commit(copy.finish(started)?.conn)
}
```

- `begin` refuses a connection that is already in a transaction. `commit` fails with
  `Server` code 25P02 when the server rolled back instead, as it does after an error.
- `copy.open_out` and `read` give the data in pieces of about 64 KiB, whatever the size of the
  table, and `copy.open_in`, `write` and `finish` take it. `stop` and `abort` end a COPY
  early. The data stays in the format the statement names; nothing decodes it.
- `conn.notices` and `conn.notifications` hold what came with the last request, at most 256
  of each. Nothing waits for a notification: send a request, such as an empty query, to
  collect them.
- `pool.take` checks a connection with an empty query and `pool.give` resets it with `ROLLBACK`
  and `DISCARD ALL`. With all connections out, `take` returns `Exhausted`.

`src/main.xsh` runs SQL from a shell. Its password comes from `PGPASSWORD`:

```sh
xsh src/main.xsh 'SELECT 1, NULL' --port PORT --user xpg
xsh src/main.xsh 'COPY items FROM STDIN' --port PORT --user xpg < items.tsv
```

## Limits and cancellation

Every request keeps at most `pg.MAX_REPLY` (64 MiB) of replies. Each message
counts 256 bytes more than its body, so 100,000 small rows count about 26 MB.
`query` and `query_all` take a lower `max_reply`. A larger reply is read to its
end and dropped, the call fails with a `Protocol` error, and the connection
stays usable. The server has then still run every statement. Parsed rows
can take several times the memory of the reply.

```xsh
let conn = pg.connect("127.0.0.1", 5432, "xpg", "postgres")?
let outcome = pg.query(conn, "SELECT pg_sleep(60)", cancel_after: 2s)
```

- `query`, `query_all`, `typed.execute` and `typed.fetch` take `cancel_after`.
  A request that has not ended by then is canceled over a second connection, also
  while rows keep coming. The call returns `Server` with code 57014, or the
  result if that came first. If the reply passes `max_reply` before the cancel
  takes effect, it returns the `Protocol` error for that instead.
  The cancel cannot hit a later request on the connection.
- It stops the server, not the reading. Rows that the server has already sent are
  still read, and if it has sent them all, the call returns the result. 200,000
  rows of one int4 fit in the socket buffers, and reading them took 9 to 16
  seconds on a busy machine.
- It limits the request, not the network. If the server stops answering, the call
  still waits.
- `pg.cancel(pg.cancel_key(conn))` does the same from another process or worker.
  The key is a secret. This cancel can hit the next request if the one it was
  meant for has just ended.
- A cancel inside a transaction leaves it failed, so roll back.

## After an error

An error leaves the connection in step with the server or closes it.

- `Io`, `Closed` and `Auth` errors, and a `Server` error whose severity is
  FATAL or PANIC, mean that the connection is closed. Every later use fails,
  also through an older `PgConn` record. This includes a single backend
  message over 16 MiB.
- After any other `Server` error and after every `Protocol` error it is usable.
  A `Protocol` error of `connect` returns no connection.

`connect` refuses a user or database name that holds a NUL. `query` and `query_all`
refuse rows that the server did not describe or did not complete.

The client sends and expects UTF-8, so do not change `client_encoding`.
Outside `copy.xsh`, `COPY` is refused with a `Protocol` error, but the server has then
already run a `COPY ... TO STDOUT`.

## Login

```xsh
let tls = pg.Tls(server_name: "db.example.com", ca_certificate: p"ca.pem")
let conn = pg.connect("10.0.0.5", 5432, "app", "shop", password:, tls:)?
```

- Without `ca_certificate` the roots of the system count. The certificate is always
  checked, and there is no fallback to an unprotected connection. A cancel goes out over
  TLS too.
- Without `tls` nothing is protected. SCRAM still hides the password, but not the data.
- `password` is used when the server asks for SCRAM-SHA-256. The login fails unless the
  server proves that it knows the password too. A server that asks for nothing is
  accepted, as in libpq.
- A server may ask for 600,000 PBKDF2 rounds at most (PostgreSQL's default is 4,096).
- A password outside printable ASCII is refused, because it would need SASLprep.
- Errors hold neither the password nor a key.

## Protocol coverage

- Startup handshake with `user`/`database`, protocol 3.0.
- Login without a password or with SCRAM-SHA-256, see [Login](#login).
  Cleartext, MD5, GSS and SSPI requests fail with `PgError.Auth`.
- TLS, with the server's certificate checked.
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

Codecs for interval, time, ranges, enums, composite types and arrays of several
dimensions, cleartext and MD5 authentication, channel binding, client certificates and
SASLprep. There is no ORM, migration tool or replication client. `PARITY.md` gives the
reasons, and `FEEDBACK.md` the XSH deficiencies found on the way.

## Running

The report needs a disposable server with trust authentication on loopback:

```sh
cd projects/xpg && xsh examples/report.xsh PORT
```

The tests need no server:

```sh
bin=$(dev/acquire)
export PATH="$bin:$PATH" XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off
xsht check projects/xpg/src/pg.xsh projects/xpg/src/mock_server.xsh projects/xpg/tests/integration.xsh
cd projects/xpg && xsht test
```

No network access, credentials, or production data are involved.
