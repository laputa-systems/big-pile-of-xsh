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
- `tests/` — 142 tests (`xsht test`), including the structured control-flow
  regressions in `tests/control_flow_test.xsh` and control-flow execution
  cases in `tests/interp_test.xsh`.
- `fixtures/` — five hand-assembled modules and two pinned WABT outputs.

## Running

```sh
bin=$(dev/acquire)
export PATH="$bin:$PATH" XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off
cd projects/xwasm
xsht check src/*.xsh tests/*.xsh
xsht test
xsh src/main.xsh fixtures/add.wasm
```

The repository lock selects the exact runtime and test runner.

## Fixtures

Each hand-assembled example was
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
executed by any test — only controlled fixtures and synthetic instructions.

## Status

The two official memory-limit fixtures match the pinned WABT validator.
Pinned WABT also agrees on store, local and alignment validation and both i64
select outcomes. Structured block/loop/if/else typing, branch/return label
types and malformed control-flow cases are covered natively, and
`tests/interp_test.xsh` executes if/else result arms, branches to the
function label (including zero structured frames), stack-top branch results
and zero-value loop backedges. `PARITY.md` records the bounded WAT
differential set accepted and rejected by the pinned WABT build. Broader
corpus coverage and wasm-tools checks remain open in `PARITY.md`.
