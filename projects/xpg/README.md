# xpg — PostgreSQL native client (XSH)

Native XSH client for the PostgreSQL frontend/backend protocol
(version 3.0). L1 vertical slice: startup handshake (no
password), simple `Query`, text-format results, error
propagation, and clean `Terminate` — all against a mock backend
that speaks the wire protocol on loopback.

**Interoperability status:** simple query, NULL and error recovery
passed against disposable PostgreSQL 16.16 and pinned 20devel servers. Other L1
features remain mock-only; see `PARITY.md`.

## Layout

| Path | Purpose |
| --- | --- |
| `src/pg.xsh` | Client library: wire codec, `connect`, `query`, `close`, typed text converters. |
| `src/mock_server.xsh` | Dev-only mock backend: canned synthetic replies, `AuthenticationOk` only, `SELECT auth_md5` sentinel that requests MD5. |
| `tests/integration.xsh` | Native protocol and mock-backed tests. |
| `tests/postgres_check.xsh` | Scoped real-server check against a disposable trust-authenticated server. |
| `xsht-config.ini` | `module_path = .` so `use src.pg` resolves from the lane root. |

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

## What works (L1)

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

## Deliberately not in L1

Extended query protocol (Parse/Bind/Execute/Sync), prepared
statements, binary formats, COPY, transactions beyond observing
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
