# xwasm — parity ledger

Frozen denominator (L0, 2026-12-20). Pins: spec `281d7a72812a99624ab144b791c8349833ec2bb8`,
WABT `4fdb5de2550cb2816fbeb2c84de5d7b55d469257`, wasm-tools `c42b6f1e79b4aa64cc5fa570d4bcaba3139a5f2c`.
See `reference.lock.json` for the toolchain lock and oracle availability.

## L1 — binary decoder / encoder + inspection

| Feature | Required | Status | Evidence |
|---|---|---|---|
| Magic/version header, section framing, LEB128 (u/s, overflow + truncation) | yes | partial | Signed extrema and invalid tenth bytes in `tests/leb_probe.xsh` and `tests/integers_test.xsh`. Counts, sizes and indices take at most five bytes and 2^32 - 1; `i32.const` at most five bytes and the s32 range; `i64.const` at most ten bytes. Compared with WABT in [malformed modules](#malformed-modules). |
| Type section (func types, val types) | yes | done | `tests/decode_test.xsh::decode_add_type` |
| Function section (type indices) | yes | done | `decode_add_header` |
| Memory section (limits flags 0/1) | yes | done | `decode_mem_section` |
| Export section (func/table/mem/global kinds) | yes | done | `decode_add_export` |
| Code section (locals, all scoped opcodes, memargs) | yes | done | `decode_add_body`, `decode_sum_body` |
| Section order / duplicate / unknown-section rejection | yes | done | `decode_out_of_order`, `decode_duplicate_section`, `decode_unknown_section` |
| Encoder: decode→encode byte round-trip | yes | done | `tests/encode_test.xsh` (5 round-trips + empty-module decode) |
| Inspector CLI (`src/main.xsh`) | yes | done | run on all 5 fixtures: `valid` |
| Cross-check vs WABT / wasm-tools | yes | partial | 68 WAT cases, 100 raw modules and the memory maximum cases below. wasm-tools remains open. |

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

See [choose.wat](reference/choose.wat).

### Malformed modules

[malformed.txt](reference/malformed.txt) holds 100 modules as bytes, for errors
that WAT cannot express. `reference/malformed.sh`, which `dev/oracle xwasm` runs,
writes each one to a file and gives that file to WABT's `wasm-validate` and to
xwasm. `tests/malformed_test.xsh` checks the same rows without WABT.

| Verdict | Rows | Meaning |
|---|---:|---|
| valid | 27 | Both accept |
| invalid | 63 | Both reject |
| refused | 10 | WABT accepts, xwasm rejects |

The rows cover LEB128 lengths and ranges up to 2^63 - 1 for sizes, counts,
offsets, limits, indices and constants; value types; export names that are not
UTF-8; the limits flag; and the local count. Offsets and memory limits may use
up to ten bytes, as WABT allows because it reads them as 64-bit fields. A value
above 2^32 - 1 or 65,536 pages is then rejected.

xwasm refuses these on purpose:

- more than one memory, and a load or store that names its memory
- 64-bit memories
- `v128`, `funcref` and `externref`
- a value type written in more than one byte. The specification defines one
  byte; WABT reads a signed LEB128 number.
- a block type that is a type index
- custom sections, like the other sections listed under
  [execution cases](#execution-cases)
- more than 1,000,000 locals in all functions together. A body of seven bytes can
  declare 50,000 locals, so the limit for one function does not bound memory.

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

The [executable corpus](reference/cases.txt) begins with 20 valid and 21 invalid control cases. `dev/check oracle-xwasm` feeds every module to WABT and the XSH validator.

Structural malformed cases that WAT syntax cannot express cleanly are covered
natively in `tests/control_flow_test.xsh`: missing end, stray end after the
function end, `else` without `if`, duplicate `else`, and an invalid block-type
byte.

Pinned `wat2wasm --no-check` followed by `wasm-validate` agreed on all
15 local cases. Seven passed and eight failed.

See rows 42–56 of the [executable corpus](reference/cases.txt).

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
| i32/i64 arithmetic, wrapping, signed/unsigned div/rem traps | yes | partial | Every operation the interpreter supports matches WABT on 14 operand pairs (`numeric` in [execution cases](#execution-cases)). `reference/integers.wat` and `reference/words.wat` hold older boundary cases. clz, ctz, popcnt, rotl and rotr are not decoded. |
| Control flow: block/loop/br/br_if/if/else/end/return | yes | done | `sum_to_*` (loop + br_if break), `spin_fuel_exhausted`, plus execution regressions `if_else_result_false_adds_else_arm`, `if_else_result_true_adds_then_arm`, `nested_if_else_matches_arms`, `br_to_function_label_zero_frames`, `br_if_to_function_label_zero_frames`, `br_to_function_label_from_block`, `br_result_takes_stack_top`, `br_if_result_takes_stack_top`, `loop_backedge_keeps_zero_values` |
| Memory load/store (i32/i64/f32/f64, sub-byte widths, offset) | yes | done | All 14 loads and 9 stores match WABT at 14 addresses each: aligned, across words and chunks, the last address that fits, one past it, and sums above 2^32, which trap instead of wrapping. `memory` in [execution cases](#execution-cases). |
| Calls (nested, depth-capped) | yes | done | `reference/calls.wat`: recursion, mutual recursion, argument order, memory shared both ways between caller and callee, writes kept after a trap. The depth cap of 64 callers is lower than WABT's, so only unbounded recursion is compared. No `call_indirect`. |
| Traps: unreachable, div-by-zero, overflow, memory bounds, call depth, fuel exhaustion, bad export, bad arguments | yes | done | 183 of the 1,109 WABT cases trap and the class matches. Fuel, bad exports and bad arguments have no WABT counterpart: `fuel_is_shared_with_callees`, `bad_export`, `arguments_must_match_the_function_type` |
| Fuel (instruction) budget | yes | done | One budget for a call and everything it calls: `fuel_is_shared_with_callees`, `spin_fuel_exhausted` |
| Float arithmetic (f32/f64 ops, trunc/convert) | L3 scoped | **explicitly unsupported** | Decoder accepts the opcodes; interpreter returns `Unsupported(opcode)` traps. Raw float constants now round-trip through the WABT `float_bits.wat` fixture, including negative NaN payloads. Arithmetic still requires guest rounding and trap semantics. See FEEDBACK.md. |
| Tables, globals, memory.grow, SIMD, GC, reference types, multi-memory | no | excluded | Decoder rejects unknown sections; validator rejects global ops; interpreter traps `Unsupported`. Explicit dispositions, no silent success. |

## Execution cases

`dev/oracle xwasm` builds the pinned WABT; `reference/execution.sh` then
assembles the modules below with `wat2wasm`, runs them with
`wasm-interp --run-all-exports` and with `src/run.xsh`, and compares every
line. For a memory trap WABT also prints the address and limit; only the
class is compared. The WABT output is stored as `fixtures/*.expected`, so
`tests/execution_test.xsh` checks the same lines without WABT.

| Module | Source | Results | Traps |
|---|---|---:|---:|
| `calls` | [calls.wat](reference/calls.wat) | 30 | 4 |
| `numeric` | [operations.xsh](reference/operations.xsh) | 720 | 18 |
| `memory` | [operations.xsh](reference/operations.xsh) | 359 | 161 |

The cases were written for this lane in the style of the official
`test/core` files. They are not those files, which need `wast` scripts, globals
and tables that the lane does not support. Operand pairs and addresses are
fixed lists, not exhaustive.

Of 177 one-byte opcodes (the 1.0 core and the five sign extensions), 104
execute and are compared with WABT. The other 73 are refused:

- 36 are not decoded (`BadOpcode`): `br_table`, `call_indirect`, 12 float
  comparisons, clz, ctz, popcnt, rotl and rotr for both widths, and ceil,
  floor, trunc, nearest, sqrt and copysign for both float types.
- 37 decode and trap as `Unsupported`: `global.get`, `global.set`,
  `memory.grow`, 16 float arithmetic operations, and 18 conversions between
  integers and floats or between float types. The validator rejects the two
  global operations first.

`opcode_inventory_is_complete` checks all 256 byte values against these lists.
Sections 0, 2, 4, 6, 8, 9, 11 and 12 are rejected as unknown, so custom
sections, imports, globals, tables, start functions, elements and data are
unsupported.

Writing these cases exposed errors that earlier tests did not cover, now fixed:

- A callee saw the memory from before the call and its writes were lost.
- An address with bit 31 set plus an offset could wrap into bounds.
- `memory.size` returned 1 for any nonempty memory, and its index byte was
  decoded as an `unreachable` instruction.
- Eleven opcodes were numbered wrongly in the decoder and encoder. That made
  `i32.wrap_i64` unreachable and swapped two reinterpretations. Round trips
  did not notice because both sides had the same error.
- Fuel spent in a callee was not charged to the caller.

## Memory cost

Memory is a sparse map from 512-byte chunk to 64 eight-byte cells. One mutable
local in `execute` owns it while a call runs, and a store updates one or two
cells. Before, memory was a `List[Int]` with one element per byte and each
store rebuilt the list. Bounds checks, traps and the 1024-page cap are the same,
apart from the wrapped address above.

[memory_work.wat](reference/memory_work.wat) stores COUNT words, copies them to
an address three bytes off alignment, and sums the copy. Its result equals
WABT's for each shape in `reference/execution.sh`. XSH `fefd5975`, Linux x86_64,
one run each. Instructions are callgrind totals including about 1.0 billion
to load and check the sources. Allocation is `xsht runtime-stats`
`execution.alloc_bytes` and `peak_bytes`. RSS is `/usr/bin/time` and
includes about 33 MB for the runtime.

| Version | Pages | COUNT | Stride | Instructions (M) | Allocated (MB) | Peak live (MB) | Peak RSS (MB) |
|---|---:|---:|---:|---:|---:|---:|---:|
| before | 1 | 0 | 8 | 1,327 | 6.9 | 2.4 | 36.8 |
| before | 1 | 1 | 8 | 2,382 | 15.6 | 6.6 | 38.8 |
| before | 1 | 4 | 8 | 5,516 | 41.8 | 6.6 | 39.1 |
| before | 4 | 0 | 8 | 2,348 | 19.4 | 8.7 | 41.5 |
| before | 4 | 1 | 8 | 6,540 | 53.4 | 25.5 | 56.2 |
| before | 16 | 0 | 8 | 6,435 | 69.8 | 33.9 | 64.2 |
| before | 16 | 4 | 8 | not run | 608.0 | 101.0 | 130.5 |
| after | 1 | 0 | 8 | 1,003 | 2.7 | 0.33 | 34.9 |
| after | 1 | 1 | 8 | 1,009 | 3.0 | 0.35 | 35.1 |
| after | 1 | 4 | 8 | 1,026 | 4.0 | 0.35 | 35.4 |
| after | 4 | 1 | 8 | 1,009 | 3.0 | 0.35 | 35.4 |
| after | 16 | 1 | 8 | 1,009 | 3.0 | 0.35 | 35.1 |
| after | 1 | 400 | 8 | 3,306 | 133.9 | 0.38 | 35.0 |
| after | 1024 | 0 | 8 | 1,003 | 2.7 | 0.33 | 35.1 |
| after | 1024 | 200 | 8 | 2,155 | 68.3 | 0.36 | 35.1 |
| after | 1024 | 200 | 16384 | 2,161 | 69.2 | 1.2 | 35.3 |
| after | 1024 | 400 | 16384 | 3,320 | 135.7 | 2.1 | 35.3 |

One COUNT step is two stores, two loads and the loops around them. It cost
about 1,050 million instructions on one page and 4,190 million on four. It now
costs about 5.8 million on 1 or 1,024 pages. The old version was not run on
1,024 pages: at the measured rate its list alone needs over 2 GB.

A touched chunk takes about 2.2 KB for its 512 bytes. The first store of a call
into a chunk copies that chunk, because the instance still holds the old one.
Reproduce a row with `fixtures/memory_work.sh PAGES COUNT STRIDE OUT.wasm` and
`fixtures/memory_work.xsh OUT.wasm`; the old interpreter is at `a1a50fe`.

## Denominator freeze

L1: decoder/encoder + inspection. L2: validation as above. L3: integer
arithmetic, control flow, memory, calls, traps, bounded fuel. Excluded
from the denominator: SIMD, GC, multi-memory, component model, WASI,
float arithmetic execution, tables/globals. Newer stable features get
explicit `Unsupported` diagnostics rather than silent acceptance.

## Module encoding benchmark

Run `xsh fixtures/encode.xsh 128` in this lane. The fixture decodes
`fixtures/integers.wasm` once, encodes it repeatedly, checks each copy
and prints hex. The external profile regenerates the module with WABT.
For the pre-migration implementation copy only the benchmark script
to this lane at `3f413dd` and use the same release on both sides.
The measured reduction covers both the byte concatenation change and
the fixed-width codec changes. The integer module contains no float
constants. The separate `float_bits.wat` fixture checks those bytes.
