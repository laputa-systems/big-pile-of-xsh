# xwasm

WebAssembly binary decoder, validator, encoder and reference
interpreter in native XSH. Scoped core only: integer arithmetic,
control flow, linear memory, globals, funcref tables, calls, segments, start
functions, bulk memory, float arithmetic and traps. No imports, SIMD, GC,
multi-memory or WASI (see `PARITY.md` for the denominator and exclusions).

## Layout

- `src/leb.xsh` — LEB128 unsigned/signed decode + encode.
- `src/decode.xsh` — every section of the 1.0 format except imports, plus the
  data count section. A custom section keeps its name, content and place.
- `src/float.xsh` — float operations on bit patterns.
- `src/validate.xsh` — module indices + stack-type validator.
- `src/interp.xsh` — fuel-bounded reference interpreter
  (integer, float, memory, bulk, control, global, table, call and trap subset).
- `src/encode.xsh` — module re-encoder (decode→encode round-trip).
- `src/main.xsh` — inspector CLI: decode + validate + summarize; names an
  unsupported feature.
- `src/run.xsh` — runs the exports that take no parameters and prints
  their results or traps in WABT's format (`src/report.xsh`).
- `tests/` — `xsht test`. `tests/execution_test.xsh` holds the calls, loops,
  numeric and memory cases with results from WABT; `control_flow_test.xsh`
  and `interp_test.xsh` hold structured control-flow regressions.
- `fixtures/` — five hand-assembled modules, modules and outputs from the pinned
  WABT, and the memory workload scripts. `reference.lock.json` says which is which.
- `reference/malformed.txt` — raw module bytes with WABT's verdict on each.
- `reference/features.txt` — modules with a newer feature and the name xwasm gives
  it, or `accepted`.
- `reference/wasm_tools.sh` — compares verdicts and written modules with wasm-tools.
- `reference/spec.sh` — runs the official core scripts, except the SIMD ones, and
  the memory64 scripts through xwasm and WABT; `reference/spec.expected` is its ledger.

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

A call whose arguments differ from the function type in number or type, or hold
an i32 outside -2^31 to 2^31 - 1 or an f32 pattern outside 32 bits, traps before
it runs. A function may declare 50,000 locals, as in WABT, and a module
1,000,000 in all.

The interpreter never reads the host filesystem or network, takes no
imports, spends one fuel budget across nested calls and by size on bulk copies, caps call depth at 64 and caps memory at 1024 pages. Inputs
are bounded (fuel, depth, page cap); untrusted modules are not
executed by any test — only controlled fixtures and synthetic instructions.

## Status

All 177 one-byte opcodes and the 15 bulk and saturating instructions execute.
4,225 results of multi-function calls, loops, multi-value blocks, globals, tables, segments, a start
function, integer, float, memory and bulk operations and traps match the pinned WABT
interpreter. Store cost does not depend on memory size.

Of 42,581 commands in the official core scripts without SIMD and the memory64
scripts, 35,294 pass, 7,287 are unsupported, and none fails. Most of
the unsupported ones need imports or 64-bit memories and tables. `PARITY.md` has
the counts by reason.

The two official memory-limit fixtures match the pinned WABT validator. So do
the verdicts on 207 raw modules, except for 12 that WABT
accepts and xwasm refuses on purpose (`PARITY.md`).
Pinned WABT also agrees on store, local and alignment validation and both i64
select outcomes. Structured block/loop/if/else typing, branch/return label
types and malformed control-flow cases are covered natively, and
`tests/interp_test.xsh` executes if/else result arms, branches to the
function label (including zero structured frames), stack-top branch results
and zero-value loop backedges. `PARITY.md` records the bounded WAT
differential set accepted and rejected by the pinned WABT build. The validator of
wasm-tools 1.264.0 agrees on 197 of the 207 raw modules, for listed reasons on the
others, and its printer reads the modules xwasm writes as it reads the originals.
