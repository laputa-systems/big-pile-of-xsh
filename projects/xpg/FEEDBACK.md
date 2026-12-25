# xpg — XSH deficiencies found in L0/L1

All repros run against pinned XSH `release-8a71ca7db861e02176a6e5151621bd10395ed588`
on macOS arm64. Classifications: bug / missing-primitive / ergonomics.
No upstream issues were filed from this lane; these are local
records pending producer review. Dedupe against the producer
feedback index before filing.

## 1. `bytes.pack_be` / `bytes.unpack_be` are unsigned-only (missing-primitive)

- **Expected:** signedness is selectable (e.g. a `signed:` flag
  or a negative-width convention). The API contract says "The
  requested width and signedness determine the representation",
  but no signature exposes signedness.
- **Observed:** `bytes.pack_be(-1, 2)` and `bytes.pack_be(-32768, 2)`
  return `Err`; `bytes.unpack_be([255,255], 2)` returns `65535`
  (unsigned). Negative width (`-2`) also returns `Err` for
  unpack, so width sign is not a convention.
- **Resolved in 867789772** — the client and mock use `bytes.pack_signed`
  and `bytes.unpack_signed` for signed big-endian fields. Negative lengths
  and type modifiers no longer require manual adjustment. OIDs stay unsigned.
- **Repro:** `bytes.pack_be(-1, 2)` → Err; `bytes.unpack_be(b"\xff\xff", 2)` → 65535.
- **Severity:** medium. Every binary protocol pays for this.

## 2. No hex / bit-shift integer literals or operators (missing-primitive)

- **Expected:** `0x..` literals and `<<`/`>>` for building
  big-endian fields.
- **Observed:** `0x1234` and `1 << 4` are parse errors
  (`parse.expected-expression`). Decimal literals only.
- **Impact:** wire code uses `bytes.pack_be` (decimal values)
  and explicit `+ 4294967296` arithmetic instead of shifts.
  Acceptable for L1 but noisy for bit-packed protocols.
- **Repro:** `print ${1 << 4}` → parse error.
- **Severity:** low for this lane; medium for bit-level codecs.

## 3. No PBKDF2 and no TLS client (missing-primitive, resolved)

XSH had neither PBKDF2 nor a client handshake on a `TcpConnection`, so the client refused
every request for a password and sent no `SSLRequest`.
[XSH #1353](https://github.com/laputa-systems/xsh/pull/1353) adds
`crypto.pbkdf2_hmac_sha256` and `TcpConnection.tls_connect`, and both logins use them.

Left: a `Digest` gives its bytes only as text, so `src/scram.xsh` reads them back with
`digest.base64().base64_decode()`. Expected: a method that returns the bytes. Low.

## 4. `Bytes` indexing is not allowed; `byte_at` returns `Int?` (ergonomics)

- **Expected:** `b[0]` yields a byte value like list indexing.
- **Observed:** `check.index-type`: "indexing requires List or
  Record". `Bytes.byte_at(i)` returns `Int?` (null when out of
  range), so every single-byte read needs a `??` fallback or a
  `match` on null. `Bytes.slice` is `(offset, length)`, not
  half-open `(start, end)` — `b[1..3]` brackets are half-open
  but `slice(1, 3)` is offset+length, an easy off-by-one.
- **Impact:** framing code is verbose but correct; recorded
  because it surprised the first draft (startup length read).
- **Repro:** `let b = b"abc"; print $b[1]` → check error.
- **Severity:** low.

## 5. Record values are copied; `closed`-style state cannot be mutated through a parameter (ergonomics)

- **Expected:** passing a connection record to `close` could
  flip a shared flag visible to the caller.
- **Observed:** records are value-copied (`close_it` probe:
  caller's copy stayed `closed: false`). `PgConn` state
  (transaction status, closed flag) must be returned to the
  caller (`query` returns `QueryOutcome {conn, result}`,
  `close` returns the updated `PgConn`).
- **Impact:** API shape forces outcome-returning functions.
  This is arguably correct ownership semantics, but it is a
  real design cost; documented in README.
- **Severity:** low (documented design constraint).

## 6. `match` arm bodies that are bare `return` expressions need block wrapping (ergonomics)

- **Observed:** `Err(e) => return Err(...)` as a single-line
  arm is a parse error (`expected expression`); the same arm
  inside `{ ... }` parses. The first drafts of `pg.xsh` and
  `mock_server.xsh` hit this repeatedly. `else =>` is required
  for catch-alls (`_ =>` is a parse error).
- **Impact:** more brace noise in match-heavy parsers.
- **Severity:** low.

## 7. `?` propagation is error-family strict; generic `Error` cannot flow into typed functions (ergonomics)

- **Observed:** `bytes.from_ints(...) ?` inside a
  `-> Result[_, PgError]` function is `check.try-error`
  (incompatible propagated error). Every fallible stdlib call
  needs manual `match` translation. `Err(Error(...))` is also
  removed — a declared error type is required.
- **Impact:** significant boilerplate in `pg.xsh` /
  `mock_server.xsh` (helpers `one_byte`, `utf8_of`, `text_bytes`
  exist only to translate). A `map_err`-style combinator or
  error-family conversion would remove most of it.
- **Severity:** medium for any protocol client.

## 8. `range` counts down without saying so (docs, low)

On `fefd5975`, `range(-1)` yields 0 and `range(2, 0)` yields 2 and 1.
`xsht api language:stream.range` says "Start, end, and step define the
half-open traversal" and SPEC.md does not mention a direction. The first
`decode_numeric` built its integer part with `range(weight + 1)`, where the
weight of 0.00001 is -2, and returned `1000.00001`. The comparison with pgx
caught it. An explicit `weight < 0` branch fixed it. Proposed contract: state
in both places that an end below the start counts down.

```xsh
print f"{[f"{i}" for i in range(-1)].join(" ")}"
```

## 9. No hint for `fail` or `return` in a bound `match` arm (diagnostics, low)

`else => fail "x"` works when `match` is a statement. In
`let n = match s { "a" => 1, else => fail "x" }` it needs braces. With `fail`
the errors are "expected `,` or newline after match arm" and "`else` must be
the last match arm". `guard ... else fail` already has a message of its own
(`parse.guard-else-fail`). This extends entry 6.

## 10. A stray unresolved name in a refused f-string (diagnostics, low)

`print f"{[i for i in range(1)]} {[i for i in range(2)]}"` is refused because
a list has no display text. It also reports the first `i` as an unresolved name.
With one comprehension that extra error is absent.

## 11. Returning an error inside the `if let` that matched it (bug, medium)

On `fefd5975`, `if let E.Bad {m} = e { return Err(e) }` fails `xsht check` with
`compact.indexed-build`, "ground producer value disagrees with its checked
contract", reported at line 1 of the file. Here `e` comes from a call that
returns `Result[E, E]`. With `let e = E.Bad("x")`, or without the `if let`, it
runs. `pg.converse` computes a Bool in the `if let` and returns after it.

```xsh
error E = Bad(m: Str) | Other(m: Str)
pure make() -> Result[E, E] { Ok(E.Bad("x")) }
pure f() -> Result[Int, E] {
  let e = make()?
  if let E.Bad {m} = e { return Err(e) }

  Ok(1)
}
let r = f()
print f"{r is Err(_)}"
```

## 12. An open socket is reported as closed in a `par-map` worker (diagnostics, medium)

A `TcpConnection` belongs to the worker that opened it. Only the contract of
`TcpListener.accept` says so. On `fefd5975`, a worker that uses a captured one gets
"send: the socket is closed", while the same send works before and after. With
one item in the list the worker runs in place and the send succeeds. Expected:
an error that says that the connection belongs to another worker, also for a
list of one. The first test of `pg.cancel` ran the query in one worker and the
cancel in another, and waited forever for a request that was never sent.

```xsh
let listener = net.listen("127.0.0.1", 0)?
let client = net.connect("127.0.0.1", listener.port)?
let server = listener.accept()?
let told = [1, 2] |> par-map(jobs: 2) { |n| if let Err(e) = client.send(b"hi") { e.message } else { "sent" } } |> collect()
print f"worker: {told[0]}"
print f"main:   {client.send(b"hi") is Ok(_)}"
```

## 13. A list literal does not take an optional element type from `==` (inference, low)

With `rows: List[Str?]`, `rows == ["a"]` is refused: "expected List[Str?], found
List[Str]". `rows[0] == "a"` works, and so does a literal bound with its type.
This is the list form of FB-26.

```xsh
let flat: List[Str?] = ["a"]
print f"{flat == ["a"]}"
```

## 14. A handler that returns, behind a statement without a value, is refused at run time (bug, low)

`xsht check` passes and running fails with `compact.indexed-build`, "implicit discard has no
executable value contract". `let _ = may(x) ?? { ... }` runs. Seen on `93f6b993` and still on
`5ea434df`, Linux x86_64. `copy.xsh` had this shape once and now binds the result.

```xsh
error E = Bad(message: Str)
proc may(x: Int) -> Result[Unit, E] { fail .Bad("no") when x < 0 }
proc f(x: Int) -> Result[Unit, E] {
  may(x) ?? { |lost| return Err(lost) }
}
let _ = f(1)
```

## Not deficiencies (verified working)

- `net.connect` / `net.listen` / `TcpConnection.recv|send`,
  `TcpListener.accept`, `process.spawn`/`wait`,
  `process.wait_timeout`, `process.kill`, `hash.md5` /
  `hash.sha256` (digest), `bytes.pack_be`/`unpack_be` (unsigned),
  `bytes.unpack_float`, `Float.format` / `format_number`,
  `Str.parse_int` / `parse_float`, `time.sleep`. All probed
  with `.tools/xsht check` + `.tools/xsh` runs before use.
- `Error` pattern matching with `{field}` destructuring works
  when fully qualified (`pg.PgError.Server {severity, code, message}`).
- `spawn run ${xsh} ${script} ${port_file}` with interpolated
  `Path` arguments works; the child inherits the parent's
  stdout/stderr (mock `print`s surface in test output).
