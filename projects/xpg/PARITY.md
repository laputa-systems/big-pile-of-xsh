# xpg parity ledger

Frozen at L0/L1, 2026-12-20. Pins in `reference.lock.json`.
Interoperability against a real PostgreSQL server is
**unproven** — no server binary was available on this host
(see `reference.lock.json` blockers). All evidence below is
against `src/mock_server.xsh`, an independent wire-protocol
implementation sharing no code with `src/pg.xsh`.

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
  and binary APIs. Real-server comparison deferred because no
  PostgreSQL binary is available locally (see lock).
- 2026-12-20 (L1): `error_then_recover` required draining the
  post-error `ReadyForQuery`; this was a client bug found by
  the mock, fixed in `pg.xsh::query`. No denominator change.
