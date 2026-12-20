# XSH feedback index

Single index of XSH findings and dispositions.
Lane-local detail (repros, workarounds, proposed contracts) lives in each
lane's `FEEDBACK.md`; this index deduplicates across lanes. No entry here is
an upstream issue until a producer owner accepts it — duplicates are merged,
not refiled.

Runtime pin for all entries: `release-8a71ca7db861e02176a6e5151621bd10395ed588`
(xsh + xsht, `sources.lock.json`). Initial reports 2026-12-20 on
aarch64-apple-darwin unless noted. Integration owner: coordinator.

## Consolidated findings

| # | Deficiency | Lanes | Class | Severity | Producer issue | Status |
|---|------------|-------|-------|----------|---------------|--------|
| FB-1 | No shift/bitwise operators on `Int`; `bit_and`/`bit_or` reject negatives | xarrow, xgrpc, xpg, xwasm | missing primitive | high | — | recorded, unfiled |
| FB-2 | `bytes.pack_le`/`pack_be`/`unpack_*` unsigned-only, no signedness flag | xarrow, xgrpc, xpg, xwasm | missing primitive | high | — | recorded, unfiled |
| FB-3 | No float pack / float→bits primitive (`unpack_float` only) | xarrow, xgrpc, xwasm | missing primitive | high | — | recorded, unfiled |
| FB-4 | No `UInt`/u64 literal; `Int` overflow traps (by design) | xarrow, xgrpc, xwasm | semantic limitation | medium | — | recorded, unfiled |
| FB-5 | `Bytes` not indexable/mutable; `byte_at` → `Int?` | xarrow, xpg, xwasm | missing primitive | medium | — | recorded, unfiled |
| FB-6 | No task/channel/shared-mutable-state primitive (`par-map` only, captured writes rejected) | xnats | missing primitive | high | — | recorded, unfiled |
| FB-7 | No HTTP/2 substrate in XSH (`net` is HTTP/1.1 + raw TCP) | xgrpc | missing primitive | blocker for xgrpc L2 | — | recorded, unfiled |
| FB-8 | No SCRAM/PBKDF2/TLS-client primitive (`tls_accept` is server-only) | xpg | missing primitive | high | — | recorded, unfiled |
| FB-9 | [Validator nested lookup fails lowering](../projects/xwasm/FEEDBACK.md#f7--match-bound-payloads-cannot-index-lists--bug-compiler) | xwasm | bug | high | XSH lowering | reproduced at 3f9e804, unfiled |
| FB-10 | Explicit call plus implicit invocation of main, top level runs once | xnats | usage | closed | — | withdrawn after control run |
| FB-11 | Cross-module enum pattern parsing / constructor name collisions | xgrpc, xwasm | tooling | medium | — | recorded, unfiled |
| FB-12 | `?`/`??` and error-family strictness friction; `with` requires `fs` effect | xnats, xpg, xwasm | tooling | low | — | recorded, unfiled |
| FB-13 | [Result error conversion fails generic inference](../projects/xgrpc/FEEDBACK.md#f-08--inference-for-a-result-error-conversion) | xgrpc | inference | medium | XSH checker | reproduced, unfiled |
| FB-14 | `recv`/`accept` timeout-0 poll contract undocumented | xnats | docs | medium | — | recorded, unfiled |

## Recording rules

- Expected vs observed behavior, minimal standalone XSH repro, exact
  release/platform, measured evidence, proposed generic contract.
- Classification: bug / semantic limitation / performance / missing generic
  facility / tooling. No issue from a guess.
- A fix is consumed only from a qualified release; then re-run every
  affected lane and record before/after evidence here.
- No permanent downstream workaround: temporary test-only probes must be
  isolated and removed once the producer fix lands.

## Consumption log

| Date | Release | Findings affected | Result |
|------|---------|------------------|--------|
| 2026-12-20 | `release-8a71ca7db861e02176a6e5151621bd10395ed588` (baseline) | all | baseline only; no fix consumed yet |
