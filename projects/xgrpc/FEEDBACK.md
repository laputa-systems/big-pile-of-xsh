# xgrpc — XSH deficiencies found

All entries are reproducers against release
`8a71ca7db861e02176a6e5151621bd10395ed588` on aarch64-apple-darwin,
found by probing `xsht api` and running minimal scripts. No upstream
issues were filed; dedupe against the fleet feedback index before
filing. Classifications: bug / missing-primitive / language-design.

## F-01 — No public HTTP/2 transport for gRPC; only internal one-shot client paths (blocker for RPC transport)

Checked again on 2026-12-22 at XSH `b91c6889`: the finding stands. PARITY.md has
the current table, with line numbers, and says what a cleartext unary call would
take and in which order XSH could expose it. Two things to add to the text below:
the HTTP client crate can already speak cleartext HTTP/2 (`Protocol::Http2Only`),
and XSH never selects it.

Audited 2026-12-20 against the pinned XSH toolchain
`release-7c95adff24bae1f83d050945f2c0d57d4fd6b5cb` (XSH commit
`7c95adff24bae1f83d050945f2c0d57d4fd6b5cb`) and read-only current XSH
`origin/master` `23549eaf87f398df9a298ec649d8a96bcfa37cc7` (41 commits
further; `git diff --stat 7c95adff2..origin/master` over the net crate, the net
modules and their tests is empty, so the XSH sources linked below at `23549eaf`
are the same at both revisions). Fleet substrate pinned by
`reference.lock.json`: smolith `60f80b3713eb87c95a245cc0d66624c5681aa875`.

- **Expected:** a generic, public XSH HTTP/2 transport that gRPC can
drive: multiplexed streams on one connection, HPACK and flow control
handled by the transport, response trailers delivered, per-stream
cancellation, and both client and server handshakes (TLS ALPN `h2` and
h2c prior knowledge), reusing fleet work.
- **Observed — internal substrate exists, public API missing:**
  - [crates/xsh-net/Cargo.toml:17](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/Cargo.toml#L17) depends on `h12tiny-client` with
    `http1,http2,tls`; `:25` depends on `hyper` with
    `client,http1,http2` (no server feature). [crates/xsh-net/src/lib.rs:785-842](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/lib.rs#L785-L842)
    builds `h1_client` and `auto_client`; only the Auto client sets ALPN
    `["h2","http/1.1"]` (`:825`). Rust test fixtures use the fleet
    crate as a server: root `Cargo.toml:136` puts
    `laputa-h2-futures-lite` in `[dev-dependencies]`, and
    [tests/runtime/modules.rs:2321,2421](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/tests/runtime/modules.rs#L2321) call `h2::server::handshake`;
    [crates/xsh-net/Cargo.toml](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/Cargo.toml) does not depend on it.
  - **Public surface:** `xsht api module:net` lists 16 functions, none
    HTTP/2-specific. `xsht api search:http2`, `search:h2`,
    `search:hpack`, and `search:multiplex` report `status: missing`.
    `HttpStream` exposes only `read`/`close`; `NetJob` only
    `wait`/`cancel`.
  - **Single-request paths force HTTP/1.1:** `net.request`
    ([src/runtime/eval/lowered_run/module_net.rs:167-172](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/eval/lowered_run/module_net.rs#L167-L172)), `net.download`
    (`:395-397`), `net.upload` ([crates/xsh-net/src/runtime.rs:334-336](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/runtime.rs#L334-L336),
    `lib.rs:1582-1589`), and `net.open`
    ([src/runtime/eval/lowered_run/module_net_socket.rs:193-194](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/eval/lowered_run/module_net_socket.rs#L193-L194) ->
    `runtime.rs:282-293`, `NetProtocol::Http1`;
    `response_stream.rs:147-158` runs `agent.h1_client`). `net.open` caps
    live responses at 16 (`runtime.rs:29-30,284-288`). Only `net.start`
    (`lowered_run/module_net.rs:110-115`), `net.request_many`
    ([src/runtime/eval/modules/net.rs:201-206](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/runtime/eval/modules/net.rs#L201-L206)), and `net.download_many`
    (`:295-300`) pass `NetProtocol::Auto`; each still returns one complete
    response, with no public stream handle, request-body streaming, or
    protocol/h2c selection.
  - **HPACK and flow control:** no XSH API. The pinned smolith crate owns
    HTTP/2 framing, HPACK, and stream state
    (`crates/laputa-h2-futures-lite/README.md:19`) and exposes
    `FlowControl::release_capacity`,
    `SendStream::reserve_capacity`/`poll_capacity`
    (`src/share.rs:216,306,333,562`). XSH's only response backpressure is
    `max_body_bytes` plus a 256 KiB buffer
    ([crates/xsh-net/src/response_stream.rs:15,129-138](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/response_stream.rs#L15)); no window updates
    or per-stream capacity are visible to XSH.
  - **Trailers are dropped:** [crates/xsh-net/src/lib.rs:1140-1161](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/lib.rs#L1140-L1161) reads
    only `Frame::into_data()` in the response loop; `response_headers`
    (`:1121-1130`) maps only the initial header block. `NetResponse`
    (`:739-754`) and the XSH response record ([src/modules/net.rs:388-406](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/modules/net.rs#L388-L406))
    have `headers` but no `trailers`; `ResponseStream`
    (`response_stream.rs:67-89`) returns only body bytes/end. gRPC's
    `grpc-status`/`grpc-message` trailers therefore cannot be observed.
  - **Cancellation:** `NetJob.cancel` consumes the whole job; there is no
    stream-id, RST_STREAM reason, or deadline-to-cancel API. Backend tests
    [tests/xsh/stdlib/net.xsh:873-913](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/tests/xsh/stdlib/net.xsh#L873-L913) show cancellation keeps sibling h2
    requests and the pool healthy, but the transport's
    `SendStream::send_reset`, `poll_reset`, and `trailers`/`poll_trailers`
    (smolith `src/share.rs:376,392,438,448`) are not reachable from XSH.
  - **Server side:** `net.listen`/`net.connect` are raw TCP; the only
    server HTTP parser is `net.parse_request_head`, a pure HTTP/1.1
    `httparse` wrapper ([crates/xsh-net/src/request_head.rs:1-57](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/crates/xsh-net/src/request_head.rs#L1-L57), exposed
    at [src/modules/net.rs:180-190](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/src/modules/net.rs#L180-L190)). Server TLS credentials
    (`tls_server.rs:21-52`) configure no ALPN. The probe
    `tests/http2_exposure.xsh` sends the fixed 24-byte RFC 9113 section 3.5
    client preface and a binary SETTINGS frame header through
    `net.parse_request_head`: both return `Err(.MalformedHead {..})` with
    messages `invalid HTTP version` and `invalid token`, while an HTTP/1.1
    gRPC-shaped request head parses. It is local, pure, and bounded.
- **Where the pieces belong:**
  - Generic XSH `net` transport (xsh-net, reusing smolith's
    `laputa-h2-futures-lite` and the existing h12tiny/hyper ALPN client):
    multiplexed connection/stream handles, HTTP/2 framing, HPACK,
    per-stream/connection flow control and bounded backpressure, response
    trailers, per-stream reset/cancel, and client/server protocol
    negotiation (TLS ALPN `h2`, h2c prior knowledge/upgrade). HPACK should
    stay inside the transport unless a separate raw-frame primitive is
    justified.
  - xgrpc: only gRPC message framing (`src/xgrpc/frame.xsh`), HTTP/2
    header/trailer metadata mapping (`:method POST`, `:path`,
    `content-type`, `te: trailers`, `grpc-status`, `grpc-message`), stream
    loops over the exposed stream handles, deadline -> cancel/reset
    mapping and compression flags. No HTTP/2 state machine, HPACK, or
    flow-control bookkeeping in the XSH codec lane.
- **Workaround (temporary, L1):** this lane keeps only the 9-byte frame
  header and gRPC message framing; RPC transport stays deferred.
- **Testability:** current probe/regressions are
  `tests/http2_exposure.xsh` (run by `xsht test`). Future transport fixtures
  can mirror the local HTTPS HTTP/2 harness at
  [tests/runtime/modules.rs:801-1005](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/tests/runtime/modules.rs#L801-L1005) plus the XSH contract cases at
  [tests/xsh/stdlib/net.xsh:825-935](https://github.com/laputa-systems/xsh/blob/23549eaf87f398df9a298ec649d8a96bcfa37cc7/tests/xsh/stdlib/net.xsh#L825-L935): assert preface acceptance, multiple
  concurrent streams on one connection, trailer delivery after DATA,
  flow-control backpressure with bounded buffers, sibling-safe per-stream
  cancel/reset, and server-side h2c/ALPN.
- **Classification:** missing-primitive (transport). Corrects the earlier
  summary: XSH has an internal HTTP/2-capable client substrate, but exposes
  no generic public HTTP/2 transport.

## F-02 — No shift operators; `Int` is signed 64-bit with trapping overflow

- **Expected:** `<<` / `>>` or bit-manipulation on arbitrary-width
  integers for binary codecs.
- **Observed:** the grammar has no shift operator; `Int` arithmetic
  traps on overflow (`9223372036854775807 + 1` → `integer-overflow`).
  `Int.bit_and`/`bit_or`/`clear_bits` exist but only for non-negative
  operands. Integer literals are limited to signed 64-bit.
- **Impact:** 64-bit varints and float bit patterns must be handled
  as (hi, lo) pairs with quotient/remainder arithmetic — done here,
  but every binary codec pays the same tax.
- **Classification:** missing-primitive (bit ops). A generic
  fixed-width unsigned type (or shift ops) would benefit xarrow,
  xwasm, and xgrpc alike.

## F-03 — `bytes.pack_le` / `unpack_le` signedness is width-dependent

- **Expected:** a signedness-explicit fixed-width pack/unpack.
- **Observed:** `pack_le` accepts only unsigned values in [0, 2^width−1]
  (negatives error); `unpack_le` returns unsigned for widths 1/2/4
  but signed for width 8 (`0x8000…00` → −9223372036854775808).
  `pack_be`/`unpack_be` behave the same way. Widths other than
  1/2/4/8 error.
- **Impact:** width-3 HTTP/2 length fields and signed fixed64 need
  manual byte assembly. Documented in frame.xsh (manual 3-byte
  length) and wire.xsh (pair-based fixed64).
- **Classification:** language-design / API wart (silent width-8
  sign flip is a trap).

## F-04 — Float packing (resolved in 867789772)

- **Expected:** `bytes.pack_float(value, format, endian)` mirroring
  `bytes.unpack_float`.
- **Observed:** `xsht api` lists only `unpack_float`; `Float` has
  `format_number` (converts by truncation, not bit-exact) and no
  bit access on the original release.
- **Resolution** — [XSH #932](https://github.com/laputa-systems/xsh/pull/932)
  replaces the arithmetic conversion. Compare tagged bytes with
  `dev/check oracle-xgrpc` and the packed Go boundary vectors.

## F-05 — Reference acquisition (resolved for wire probes)

The pinned Python implementation ran against the official test message
and descriptor schemas. See PARITY.md for the exact build. This was an
environment gap, not a producer deficiency.

## F-06 — Explicit module names in constructor patterns

On the baseline pair, matching `wire.Varint(hi, lo)` fails at the
comma. The original report overlooked `.Varint(hi, lo)`. This inferred
form works for the imported enum on the same release and is preferred
by lint. The message decoder uses it directly. The four optional
wire accessors are removed. [XSH #931](https://github.com/laputa-systems/xsh/pull/931)
adds the explicit syntax tested by the [FB-11 probe](../../docs/feedback-index.md#release-comparison-on-linux-arm64-musl).

## F-07 — Enum/error constructors collide with builtin names

- **Expected:** `enum Value { Int(Int), Bool(Bool), … }` to work.
- **Observed:** constructors named `Int`, `Str`, `Bytes`, `Bool`,
  `Float` are rejected as "conflicts with a built-in type", and
  `error CodecError` is rejected as a builtin error family. The
  codec uses renamed variants (`Number`, `Real`, `Flag`, `WireError`)
  throughout. Also: `##` doc comments are only allowed directly
  above `export` declarations — private helpers with `##` are
  "orphan" errors.
- **Classification:** language-design (naming restriction is
  documented behaviour, but the error family collision is
  surprising).

## F-08 — Inference for a Result error conversion

XSH infers generic callables. `pure identity(value) { value }` works with
both Int and Str in the same script. Explicit callable type parameters
are the wrong probe. Save this as lift.xsh and run `xsht check lift.xsh`
on the lane pin.

```xsh
error WireError = Truncated
error MessageError = Wire(error: WireError)
pure lift_result(result) {
  match result {
    Ok(v) => Ok(v),
    Err(e) => Err(MessageError.Wire(error: e))
  }
}
let a: Result[Int, WireError] = Ok(42)
let b: Result[Str, WireError] = Ok("yes")
let x: Result[Int, Error] = lift_result(a)
let y: Result[Str, Error] = lift_result(b)
```

The checker reports `check.local-inference` with `Build(RecoveryType)`,
and specializes the input to Int. [XSH #930](https://github.com/laputa-systems/xsh/pull/930)
restores both calls by completing the error-only branch with the sibling
success type. The original probe also requested MessageError on the
output. That narrower expectation was incorrect. An unconstrained
`Ok(v)` has the general Error family under XSH's contextual Result rules.
The lane can already retain MessageError with a single generic helper
on the original pin. Return the error early and leave the success arm
as the payload. This removes six specialized functions independently
of the producer fix. Keep the two explicit constructors in the FB-13
regression probe to distinguish the two cases.

## F-09 — Lint asks for a variant form that the grammar rejects at a line start

`lint.prefer-inferred-variant` warns on `shapes.Real(half)` as the last line of a
function, gives no help text, and exits 1. `--fix` leaves the warning. Without the
qualifier the line begins with `.Real`, which continues the line above, so
`xsht check` reports `unknown method Real on Float`. The form that satisfies both
is `(.Real(half))`, which `lint.redundant-tail-return` already suggests.

```xsh
use shapes

pure halve(n: Int) -> shapes.Value {
  let half = n.float() / 2.0
  shapes.Real(half)
}
```

`shapes.xsh` holds `export enum Value { Real(Float), Whole(Int) }`. Seen on
`fefd5975`, Linux x86_64.

- **Expected:** the warning names the parenthesized form and `--fix` writes it.
- **Classification:** diagnostics, low.

## F-10 — Reading a map entry with `get` makes the next append copy the list

`m[key] += [x]` takes constant time. After `m.get(key)` in the same iteration it
copies the whole list, even when the result is dropped at once. This made
`typed.decode` quadratic: 25 s for 48 KB.

```xsh
pure filled(n: Int) -> Int {
  var lists: Map[Int, List[Int]] = {}
  for i in range(n) {
    if lists.get(1) is Err(_) { lists[1] = [] }
    lists[1] += [i]
  }

  lists[1].len()
}
```

| Items | With `get` | With `1 not in lists` |
|---:|---:|---:|
| 1,000 | 52.6 M | 14.6 M |
| 2,000 | 166.0 M | 21.0 M |
| 4,000 | 599.8 M | 33.8 M |
| 8,000 | 2,295.5 M | 59.3 M |

Instructions counted by callgrind on `fefd5975`, Linux x86_64. FB-30 is a
walk without allocation after a call. This one allocates: 64 MB at 2,000 items.
`lists[1] = lists[1].push(i)` is slow as well.

- **Expected:** a dropped lookup result does not keep the list shared.
- **Classification:** performance, high.

## F-11 — The bits of a NaN cannot be kept

`bytes.unpack_float` reads any NaN and `bytes.pack_float` documents one canonical
NaN. No other call gives a `Float`'s bits, so a decoder that offers `Float` values
cannot write back what it read. Go keeps the bits, Python does not.

- **Expected:** a bits accessor, or a packing mode that keeps the NaN.
- **Classification:** missing primitive, low.

## F-12 — `fail .Variant` as a bare match arm reports an unresolved name

- **Repro:** `else => fail .Bad(n:),` as the last arm of `let x = match n { ... }`.
- **Expected:** the diagnostic of FB-36, or better, the advice to add braces.
- **Observed on `fefd5975`:** ``check.unresolved-name: unresolved name `fail` ``,
  because the arm is read as the field `.Bad` of a name `fail`. With braces it
  passes. This is another form of FB-36, not a new defect.
- **Classification:** diagnostics, low.

## F-13 — `return if` refuses branches that are calls returning a Result

```xsh
type Step = {next: Int}

pure one(n: Int) -> Result[Step] { Ok(Step(next: n)) }

pure pick(n: Int) -> Result[Step] {
  return if n == 1 { one(n) } else { one(n + 1) }
}
```

`xsht check` says `expected Record, found Result[Record, Error]` for both calls. The
same `if` passes without `return`, and so does `return if` with `Ok(...)` and
`Err(...)` in its branches. `return match` behaves like `return if`. Seen on
`547ec45a` and `6a1d52c9`, Linux x86_64. The lane uses two `return ... when` lines.

- **Expected:** a branch may be any expression that `return` takes alone.
- **Classification:** bug, medium.

## F-14 — JSON numbers above 63 bits cannot be read, and no call keeps their text

`json.decode("18446744073709551615")` fails with `CodecError.Overflow`, as documented.
JavaScript, Go and Protobuf peers write such numbers, and upstream's conformance suite
requires `{"optionalUint64": 18446744073709549568}` to be read. A `Float` in its place
would lose digits. `src/xgrpc/jsontext.xsh` is a reader of 180 lines for this reason alone:
it keeps each number as text. It takes about 2 us for each byte that it looks at.

- **Expected:** an option of `json.decode` that gives numbers as text, like Go's
  `UseNumber` and Python's `parse_int`.
- **Classification:** missing primitive, medium.

## F-15 — A regular expression cannot be matched at an offset, and `Regex.find` keeps every match

A tokenizer needs the match that starts at a given byte. `Regex.find` gives all
matches of the text at once, at about 800 bytes each, and slicing the rest of the text for
every token takes quadratic time.

```xsh
proc main(n: Str) [error, io] {
  let text = "0,".repeat(n as Int)?
  print f"{rx"[0-9]+|,".find(text).len()}"
}
```

| Text | Matches | Peak memory |
|---:|---:|---:|
| 2 KB | 2,000 | 23 MB |
| 200 KB | 200,000 | 189 MB |
| 1 MB | 1,000,000 | 856 MB |

Seen on `6a1d52c9`, Linux x86_64.

- **Expected:** `Regex.match_at(text, offset)`, or a stream of matches.
- **Classification:** missing primitive, medium.

## F-16 — `fail` takes a constructor but not an error value

`fail .Wrong(name:)` works. With `pure wrong(name: Str) -> Bad`, `fail wrong("n")` is
refused with `expected Str, found Bad`, although `Err(wrong("n"))` is accepted in the same
place. A function that builds one error for many callers therefore needs
`return Err(...) when` instead of `fail ... when`, or a constructor around it.

- **Expected:** `fail` takes a value of the function's error type.
- **Classification:** language design, low.

## F-17 — Two parsers do more or less than their contracts say

- `Str.parse_float` promises an error for "malformed or non-finite input".
  `"1e400".parse_float()` gives `Infinity` and `"nan".parse_float()` gives `NaN`.
- `Str.base64_decode` promises an error for an "invalid alphabet or padding". It
  accepts `A Q==` and `AQ`. It refuses `AR==`, where only spare bits differ from `AQ==`,
  and has no form for the URL alphabet. JSON for Protobuf needs all four decided the other
  way, so the lane checks the text first and pads it with `A`.

Seen on `6a1d52c9`, Linux x86_64.

- **Expected:** the contracts say what happens, and base64 has a strict and a URL form.
- **Classification:** documentation and missing primitive, low.
