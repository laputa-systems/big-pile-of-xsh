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
| Cross-check vs WABT / wasm-tools on a real module | yes (L1) | **BLOCKED** | No `wat2wasm`/`wasm-tools`/`wasmtime` binary exists locally and none was buildable offline (no source checkout, no network build). Fixtures are hand-assembled and structurally re-verified with an independent Python parser; expected values hand-computed. Blocker, not a parity claim. |

## L2 — validation

| Feature | Required | Status | Evidence |
|---|---|---|---|
| Module indices (types, funcs, bodies, exports, memory limits) | yes | done | `validate_add/sum/mem/div/spin` |
| Stack-type discipline (unknown = Any), control frames, block results | yes | done | validator `validate_body`; all 5 fixtures validate |
| Local/call/branch index checks | yes | done | validator; negative cases not yet pinned by tests (see below) |
| Negative validation cases (bad type index, stack underflow, bad branch) | yes | partial | validator emits the errors; dedicated negative tests are a gap — the fixtures are all valid modules. Recorded as a follow-up, not claimed. |

The memory maximum boundary cases in `tests/memory_limits_test.xsh` encode
`(memory 0 65536)` and `(memory 0 65537)` from the pinned official
[`test/core/memory.wast`](https://github.com/WebAssembly/spec/blob/281d7a72812a99624ab144b791c8349833ec2bb8/test/core/memory.wast).
That source has SHA-256 `fd3d84dd0bd5f6632eff0c29249329194df9fbae146d2769f717ec849080e31a`.
The negative case failed before the maximum limit check and passes after it;
the positive boundary passes. These are manually encoded reproductions of two
official cases, not a run of the complete corpus or independent oracle.
WABT and wasm-tools remain unavailable; the external qualification gate stays open.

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
