# xwasm

WebAssembly binary decoder, validator, encoder and reference
interpreter in native XSH. Scoped core only: integer arithmetic,
control flow, linear memory, calls and traps — no SIMD, GC,
multi-memory, tables, globals, WASI, or float arithmetic execution
(see `PARITY.md` for the frozen denominator and exclusions).

## Layout

- `src/leb.xsh` — LEB128 unsigned/signed decode + encode.
- `src/decode.xsh` — sections 1 (types), 3 (functions), 5 (memory),
  7 (exports), 10 (code); all scoped opcodes.
- `src/validate.xsh` — module indices + stack-type validator.
- `src/interp.xsh` — fuel-bounded reference interpreter
  (integer/memory/control/call/trap subset).
- `src/encode.xsh` — module re-encoder (decode→encode round-trip).
- `src/main.xsh` — inspector CLI: decode + validate + summarize.
- `tests/` — 42 tests (`xsht test`).
- `fixtures/` — five hand-assembled `.wasm` modules.

## Running

```sh
cd projects/xwasm
../../.tools/xsht check src/*.xsh tests/*.xsh
../../.tools/xsht test
../../.tools/xsh src/main.xsh fixtures/add.wasm
```

Only the pinned `.tools/xsh` / `.tools/xsht` are used
(`release-8a71ca7db861e02176a6e5151621bd10395ed588`).

## Fixtures

Hand-assembled from the spec text (no foreign tooling was available;
see the oracle blocker in `reference.lock.json`). Each was
structurally re-verified with an independent Python section parser,
and expected results were computed by hand:

| Fixture | Export | Expected |
|---|---|---|
| `add.wasm` | `add(i32, i32) -> i32` | `add(2, 3) = 5`; wraps at `2^31-1 + 1` |
| `sum_to.wasm` | `sum_to(i32) -> i32` | sum of `0..n-1`: `sum_to(5) = 10` |
| `mem.wasm` | `mem() -> i32` | stores 42 at address 0, loads it back |
| `div.wasm` | `div(i32, i32) -> i32` | `div(10, 3) = 3`; `div(10, 0)` traps |
| `spin.wasm` | `spin() -> ()` | infinite loop; exhausts fuel |

## Safety

The interpreter never reads the host filesystem or network, takes no
imports, caps call depth at 64 and caps memory at 1024 pages. Inputs
are bounded (fuel, depth, page cap); untrusted modules are not
executed by any test — only the five hand-authored fixtures.

## Status

L0 inventory + L1/L3 vertical slice complete: 42 tests pass.
L2 validation is implemented for the scoped core; negative-case
tests and WABT/wasm-tools cross-checking are recorded as gaps in
`PARITY.md` (oracle binaries unavailable offline).
