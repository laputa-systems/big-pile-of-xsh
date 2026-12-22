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
- `src/run.xsh` — runs the exports that take no parameters and prints
  their results or traps in WABT's format (`src/report.xsh`).
- `tests/` — `xsht test`. `tests/execution_test.xsh` holds the calls, loops,
  numeric and memory cases with results from WABT; `control_flow_test.xsh`
  and `interp_test.xsh` hold structured control-flow regressions.
- `fixtures/` — five hand-assembled modules, modules and outputs from the pinned
  WABT, and the memory workload scripts. `reference.lock.json` says which is which.
- `reference/malformed.txt` — raw module bytes with WABT's verdict on each.

## Running

```sh
bin=$(dev/acquire)
export PATH="$bin:$PATH" XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off
cd projects/xwasm
xsht check src/*.xsh tests/*.xsh
xsht test
xsh src/main.xsh fixtures/add.wasm
xsh src/run.xsh fixtures/calls.wasm
```

The repository lock selects the exact runtime and test runner.

## Fixtures

The WABT modules come from sources in `reference/`. Each of the five
hand-assembled examples was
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

A call whose arguments differ from the function type in number or type traps
before it runs. A function may declare 50,000 locals, as in WABT, and a module
1,000,000 in all.

The interpreter never reads the host filesystem or network, takes no
imports, spends one fuel budget across nested calls, caps call depth at 64 and caps memory at 1024 pages. Inputs
are bounded (fuel, depth, page cap); untrusted modules are not
executed by any test — only controlled fixtures and synthetic instructions.

## Status

104 of 177 one-byte opcodes execute, and 1,109 results of
multi-function calls, loops, numeric and memory operations and traps match
the pinned WABT interpreter. The other 73 are refused explicitly. Store cost
does not depend on memory size. `PARITY.md` has the cases, the list of refused
opcodes and the measurements.

The two official memory-limit fixtures match the pinned WABT validator. So do
the verdicts on 100 raw modules, 63 of them malformed, except for 10 that WABT
accepts and xwasm refuses on purpose (`PARITY.md`).
Pinned WABT also agrees on store, local and alignment validation and both i64
select outcomes. Structured block/loop/if/else typing, branch/return label
types and malformed control-flow cases are covered natively, and
`tests/interp_test.xsh` executes if/else result arms, branches to the
function label (including zero structured frames), stack-top branch results
and zero-value loop backedges. `PARITY.md` records the bounded WAT
differential set accepted and rejected by the pinned WABT build. Broader
corpus coverage and wasm-tools checks remain open in `PARITY.md`.
