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
| Stack-type discipline, control frames, block results | yes | done | `tests/control_flow_test.xsh` covers block/loop/if/else frames, label and end types, exact frame heights, branch/return operand types and unreachable polymorphism; five valid programs plus `tests/body_test.xsh`. `local.get/set/tee` resolve parameter and declared-local types; `select` checks the two operand types and preserves the result type. Memory instructions reject alignment exponents above their natural width (`alignment_*`), including on unreachable paths. |
| Local/call/branch index checks | yes | done | `unknown_local`, `unknown_local_set`, `unknown_local_tee`, `unknown_local_declared_bound`, `unknown_function`, `unknown_label` cover out-of-range operands. Branches now include the implicit function label (`control_branch_to_function_label`, `control_branch_from_block_to_function_label`) and reject out-of-range depths (`control_branch_index_out_of_range`). |
| Negative validation cases | yes | partial | Missing operands, extra results, missing end, missing memory, wrong store types and local type mismatches/underflows plus control-flow regressions: if without else, duplicate/stray else, stray end, extra block values, branch/return type and underflow errors, malformed block-type decode, invalid memory alignments including unreachable `i32.load align=8`, and unsupported table/global exports (`unsupported_table_export`, `unsupported_global_export`). Bad type index remains open. |

Local validation resolves the function-type parameters first, then the body's
declared locals. `local.get` pushes that concrete value type, `local.set`
pops and requires it, and `local.tee` pops and pushes the same type back; all
three still reject out-of-range indices. Positive and negative cases live in
`tests/body_test.xsh` (`local_get_*`, `local_set_*`, `local_tee_*`,
`local_param_and_declared_indices`, `unknown_local_set/tee/declared_bound`).

The validator models an implicit function frame plus block, loop and if
frames. Each frame carries its entry height, label types and end result
types; loop labels take no operands while block and if labels take their
result type. Branch and return operands are checked against target label
types, `if` requires an `else` arm when the block type has a result, `else`
must belong to an `if` and may appear once, extra values inside a block are
rejected, and trailing instructions after the function's final `end` are
rejected. `unreachable` makes the current frame polymorphic down to its
height, so unreachable operand pops succeed while concrete pushed values are
still checked. Malformed end/else placement returns `UnbalancedBlock` or
`MissingEnd`; branch arity/type errors return `BrIndex`, `StackUnderflow` or
`StackTypeMismatch`. The interpreter preserves tagged values through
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

### Structured control-flow WAT differential vectors (bounded)

Each vector below mirrors a native regression in
`tests/control_flow_test.xsh` and stays within opcodes the scoped core decodes
and validates: i32/i64 constants, integer arithmetic and comparisons, drop,
select, local.get, call, block/loop/if/else/br/br_if/return/unreachable, and
linear memory. Compare each with the pinned WABT build using
`wat2wasm --no-check case.wat -o case.wasm` followed by
`wasm-validate case.wasm`: valid vectors must exit 0 and invalid vectors must
exit nonzero. Using the pinned WABT build (`wat2wasm --version` 1.0.42),
`wat2wasm --no-check` followed by `wasm-validate` accepted all 20 valid
vectors (exit 0) and rejected all 21 invalid vectors (exit nonzero). The
final valid/invalid pair are the real-callee cases aligned with
`tests/control_flow_test.xsh::control_call_result_inside_block`. For alignment,
`(module (memory 1) (func (result i32) i32.const 0 i32.load align=4))` was
accepted and `(module (memory 1) (func (result i32) unreachable i32.load
align=8))` was rejected with `alignment must not be larger than natural
alignment (4)`.

Valid (20)

- `(module (func (result i32) block (result i32) i32.const 7 end))`
- `(module (func (result i32) i32.const 1 if (result i32) i32.const 2 else i32.const 3 end))`
- `(module (func i32.const 1 if nop end))`
- `(module (func (param i32) (result i32) local.get 0 if (result i32) block (result i32) i32.const 1 end else i32.const 2 end))`
- `(module (func (result i32) block (result i32) i32.const 1 br 0 i32.const 2 end))`
- `(module (func (result i32) block (result i32) i32.const 5 i32.const 1 br_if 0 end))`
- `(module (func (result i32) loop (result i32) br 0 end))`
- `(module (func (result i32) i32.const 1 br 0))`
- `(module (func (result i32) block i32.const 4 br 1 end i32.const 0))`
- `(module (func (result i32) block (result i32) loop i32.const 9 br 1 end i32.const 0 end))`
- `(module (func (result i32) i32.const 1 return))`
- `(module (func (result i32) unreachable))`
- `(module (func (result i32) unreachable i32.add i64.const 1 drop))`
- `(module (func (result i32) unreachable select))`
- `(module (func (result i32) block (result i32) unreachable end))`
- `(module (func (result i32) i32.const 1 if (result i32) i32.const 2 br 1 else i32.const 3 end))`
- `(module (func (result i64) block (result i64) i64.const 1 i64.const 2 i32.const 0 select end))`
- `(module (memory 1) (func (result i32) block (result i32) i32.const 0 i32.load end))`
- `(module (memory 1) (func (result i32) block (result i32) i32.const 0 i64.const 1 i64.store i32.const 5 end))`
- `(module (func $f (result i32) i32.const 7) (func (result i32) block (result i32) call $f end))`

Invalid (21)

- `(module (func (result i32) i32.const 1 if (result i32) i32.const 2 end))`
- `(module (func (result i32) i32.const 1 if (result i32) unreachable end))`
- `(module (func (result i32) i32.const 1 if (result i32) i64.const 2 else i32.const 3 end))`
- `(module (func (result i32) i32.const 1 if (result i32) i32.const 2 else i64.const 3 end))`
- `(module (func (result i32) i64.const 1 if (result i32) i32.const 2 else i32.const 3 end))`
- `(module (func (result i32) block (result i32) i32.const 1 i32.const 2 end))`
- `(module (func (result i32) block (result i32) i64.const 1 end))`
- `(module (func (result i32) block (result i32) end))`
- `(module (func (result i32) loop (result i32) i64.const 1 end))`
- `(module (func (result i32) block (result i32) br 0 end))`
- `(module (func (result i32) block (result i32) i64.const 1 br 0 end))`
- `(module (func block br 2 end))`
- `(module (func (param i64) block local.get 0 br_if 0 end))`
- `(module (func (result i32) block (result i32) i32.const 1 br_if 0 drop i32.const 2 end))`
- `(module (func (result i32) i64.const 1 return))`
- `(module (func (result i32) return))`
- `(module (func (result i32) br 0))`
- `(module (func (result i32) nop))`
- `(module (func $f (result i32) i32.const 7) (func (result i64) block (result i64) call $f end))`
- `(module (memory 1) (func (result i64) block (result i64) i32.const 0 i32.load end))`
- `(module (memory 1) (func (result i32) block (result i32) i32.const 0 i32.const 1 i64.store i32.const 5 end))`

Structural malformed cases that WAT syntax cannot express cleanly are covered
natively in `tests/control_flow_test.xsh`: missing end, stray end after the
function end, `else` without `if`, duplicate `else`, and an invalid block-type
byte.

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
| Control flow: block/loop/br/br_if/if/else/end/return | yes | done | `sum_to_*` (loop + br_if break), `spin_fuel_exhausted`, plus execution regressions `if_else_result_false_adds_else_arm`, `if_else_result_true_adds_then_arm`, `nested_if_else_matches_arms`, `br_to_function_label_zero_frames`, `br_if_to_function_label_zero_frames`, `br_to_function_label_from_block`, `br_result_takes_stack_top`, `br_if_result_takes_stack_top`, `loop_backedge_keeps_zero_values` |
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
