# xwasm — parity ledger

Frozen denominator (L0, 2026-12-20). Pins: spec `281d7a72812a99624ab144b791c8349833ec2bb8`,
WABT `4fdb5de2550cb2816fbeb2c84de5d7b55d469257`, wasm-tools `c42b6f1e79b4aa64cc5fa570d4bcaba3139a5f2c`.
See `reference.lock.json` for the toolchain lock and oracle availability.

## L1 — binary decoder / encoder + inspection

| Feature | Required | Status | Evidence |
|---|---|---|---|
| Magic/version header, section framing, LEB128 (u/s, overflow + truncation) | yes | done | `src/leb.xsh`, `tests/leb_probe.xsh` (6 tests) |
| Type section (func types, val types) | yes | done | `tests/decode_test.xsh::decode_add_type` |
| Function section (type indices) | yes | done | `decode_add_header` |
| Memory section (limits flags 0/1) | yes | done | `decode_mem_section` |
| Export section (func/table/mem/global kinds) | yes | done | `decode_add_export` |
| Code section (locals, all scoped opcodes, memargs) | yes | done | `decode_add_body`, `decode_sum_body` |
| Section order / duplicate / unknown-section rejection | yes | done | `decode_out_of_order`, `decode_duplicate_section`, `decode_unknown_section` |
| Encoder: decode→encode byte round-trip | yes | done | `tests/encode_test.xsh` (5 round-trips + empty-module decode) |
| Inspector CLI (`src/main.xsh`) | yes | done | run on all 5 fixtures: `valid` |
| Cross-check vs WABT / wasm-tools | yes | partial | WABT memory maximum cases below. wasm-tools remains open. |

## L2 — validation

| Feature | Required | Status | Evidence |
|---|---|---|---|
| Module indices (types, funcs, bodies, exports, memory limits) | yes | done | `validate_add/sum/mem/div/spin` |
| Stack-type discipline, control frames, block results | yes | partial | Five valid programs plus `tests/body_test.xsh`. `local.get/set/tee` resolve parameter and declared-local types; `select` checks the two operand types. Control-frame checks remain partial. |
| Local/call/branch index checks | yes | partial | `unknown_local`, `unknown_local_set`, `unknown_local_tee`, `unknown_local_declared_bound`, `unknown_function`, `unknown_label` cover out-of-range operands. Function-label branches remain open. |
| Negative validation cases | yes | partial | Missing operands, extra results, missing end, missing memory, wrong store types and local type mismatches/underflows. Bad type index remains open. |

Local validation resolves the function-type parameters first, then the body's
declared locals. `local.get` pushes that concrete value type, `local.set`
pops and requires it, and `local.tee` pops and pushes the same type back; all
three still reject out-of-range indices. Positive and negative cases live in
`tests/body_test.xsh` (`local_get_*`, `local_set_*`, `local_tee_*`,
`local_param_and_declared_indices`, `unknown_local_set/tee/declared_bound`).

The validator checks function results in declaration order. Branch target
types, implicit function labels, unreachable polymorphism and return
operand types remain open. The interpreter preserves tagged values through
local writes and selects the first operand for a nonzero condition.
For the `select_and_locals_preserve_i64` case, build target `wasm-interp`
and compile the following with `wat2wasm`. Run `wasm-interp choose.wasm
--run-all-exports`. WABT returned unsigned 18446744069414584318 and
4294967297, matching the native signed values −4294967298 and 4294967297.

```wat
(module
  (func $choose (param i32) (result i64) (local i64)
    i64.const 4294967297 local.set 1 local.get 1
    i64.const -4294967298 local.get 0 select local.tee 1 drop local.get 1)
  (func (export "zero") (result i64) i32.const 0 call $choose)
  (func (export "one") (result i64) i32.const 1 call $choose))
```

Pinned `wat2wasm --no-check` followed by `wasm-validate` agreed on all
15 local cases below. Seven passed and eight failed.

Valid cases

- `(module (func (param i32) (result i32) local.get 0))`
- `(module (func (result i64) (local i64) i64.const 1 local.set 0 local.get 0))`
- `(module (func (param i32) i32.const 1 local.set 0))`
- `(module (func (local i64) i64.const 1 local.set 0))`
- `(module (func (param i32) (result i32) i32.const 2 local.tee 0 local.get 0 i32.add))`
- `(module (func (result i32) (local i32) i32.const 7 local.tee 0))`
- `(module (func (param i32) (result i64) (local i64) i32.const 1 local.set 0 i64.const 2 local.set 1 local.get 1))`

Invalid cases

- `(module (func (param i32) (result i64) local.get 0))`
- `(module (func (result i32) (local i64) local.get 0))`
- `(module (func (param i32) i64.const 1 local.set 0))`
- `(module (func (local i64) i32.const 1 local.set 0))`
- `(module (func (param i32) local.set 0))`
- `(module (func (param i32) i64.const 1 local.tee 0 drop))`
- `(module (func (param i32) local.tee 0 drop))`
- `(module (func (param i32) local.get 1 drop))`

For the store comparisons, build the same WABT revision below with targets
`wat2wasm wasm-validate`. Run `wat2wasm --no-check case.wat -o case.wasm`
then `wasm-validate case.wasm`. Use
`(module (memory 1) (func i32.const 0 i64.const 0 i64.store))` with
`i64.store`, `i64.store8`, `i64.store16` and `i64.store32`. All four pass.
Changing the value to i32 fails for every width. Reversing the operands
of the full store fails too. Without a memory, both the full store and
`(module (func i32.const 0 i32.load drop))` fail. The native body tests
use the corresponding binary encodings for nine store cases and decoded
instructions for the two missing-memory cases.

The memory maximum boundary cases in `tests/memory_limits_test.xsh` encode
`(memory 0 65536)` and `(memory 0 65537)` from the pinned official
[`test/core/memory.wast`](https://github.com/WebAssembly/spec/blob/281d7a72812a99624ab144b791c8349833ec2bb8/test/core/memory.wast).
That source has SHA-256 `fd3d84dd0bd5f6632eff0c29249329194df9fbae146d2769f717ec849080e31a`.
Build the locked WABT checkout with `cmake -S . -B build -G Ninja -DBUILD_TESTS=OFF -DBUILD_LIBWASM=OFF`,
then `cmake --build build --target wast2json wasm-validate`. Run
`wast2json memory.wast -o memory.json` in scratch using those binaries.
The entries at lines 9 and 65 produce memory.6.wasm and memory.23.wasm.
Check both hashes in reference.lock.json. `wasm-validate` accepts the former
and rejects the latter for exceeding 65536 pages. The native tests read
these exact binaries. These are the two official corpus cases compared.

## L3 — interpreter (scoped core)

| Feature | Required | Status | Evidence |
|---|---|---|---|
| i32/i64 arithmetic, wrapping, signed/unsigned div/rem traps | yes | done | `add_wrap`, `add_negative`, `div_ok`, `div_neg`, `div_trap_zero` |
| Control flow: block/loop/br/br_if/if/else/end/return | yes | done | `sum_to_*` (loop + br_if break), `spin_fuel_exhausted` |
| Memory load/store (i32/i64, sub-byte widths, offset) | yes | done | `mem_roundtrip` (store 42, load it) |
| Calls (nested, depth-capped) | yes | done (mechanism) | Call dispatch + depth cap 64; no multi-function fixture yet |
| Traps: div-by-zero, fuel exhaustion, bad export | yes | done | `div_trap_zero`, `spin_fuel_exhausted`, `bad_export` |
| Fuel (instruction) budget | yes | done | `spin_fuel_exhausted` (100 fuel) |
| Float arithmetic (f32/f64 ops, trunc/convert) | L3 scoped | **explicitly unsupported** | Decoder accepts the opcodes; interpreter returns `Unsupported(opcode)` traps. f32/f64 arithmetic needs IEEE-754 handling XSH does not expose (no f32 type, no float→bits). See FEEDBACK.md. |
| Tables, globals, memory.grow, SIMD, GC, reference types, multi-memory | no | excluded | Decoder rejects unknown sections; validator rejects global ops; interpreter traps `Unsupported`. Explicit dispositions, no silent success. |

## Denominator freeze

L1: decoder/encoder + inspection. L2: validation as above. L3: integer
arithmetic, control flow, memory, calls, traps, bounded fuel. Excluded
from the denominator: SIMD, GC, multi-memory, component model, WASI,
float arithmetic execution, tables/globals. Newer stable features get
explicit `Unsupported` diagnostics rather than silent acceptance.
