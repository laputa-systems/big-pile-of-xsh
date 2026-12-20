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
| FB-2 | Integer pack rejects negatives. Unpack uses signed interpretation only at width 8 | xarrow, xgrpc, xpg, xwasm | missing primitive | high | — | recorded, unfiled |
| FB-3 | No float pack / float→bits primitive (`unpack_float` only) | xarrow, xgrpc, xwasm | missing primitive | high | — | recorded, unfiled |
| FB-4 | `UInt` exists. Full unsigned 64-bit wire range exceeds the `Int` result of `parse_uint` | xarrow, xgrpc, xwasm | semantic limitation | medium | — | recorded, unfiled |
| FB-5 | `Bytes` not indexable/mutable; `byte_at` → `Int?` | xarrow, xpg, xwasm | missing primitive | medium | — | recorded, unfiled |
| FB-6 | No task/channel/shared-mutable-state primitive (`par-map` only, captured writes rejected) | xnats | missing primitive | high | — | recorded, unfiled |
| FB-7 | No HTTP/2 substrate in XSH (`net` is HTTP/1.1 + raw TCP) | xgrpc | missing primitive | blocker for xgrpc L2 | — | recorded, unfiled |
| FB-8 | No SCRAM/PBKDF2/TLS-client primitive (`tls_accept` is server-only) | xpg | missing primitive | high | — | recorded, unfiled |
| FB-9 | [Result arm loses the index type during lowering](../projects/xwasm/FEEDBACK.md#f7--result-arm-loses-the-index-type-during-lowering) | xwasm | bug | high | XSH lowering | standalone and validator reproduced, unfiled |
| FB-10 | Explicit call plus implicit invocation of main, top level runs once | xnats | usage | closed | — | withdrawn after control run |
| FB-11 | Cross-module enum pattern parsing / constructor name collisions | xgrpc, xwasm | tooling | medium | — | recorded, unfiled |
| FB-12 | `?`/`??` and error-family strictness friction; `with` requires `fs` effect | xnats, xpg, xwasm | tooling | low | — | recorded, unfiled |
| FB-13 | [Result error conversion fails generic inference](../projects/xgrpc/FEEDBACK.md#f-08--inference-for-a-result-error-conversion) | xgrpc | inference | medium | XSH checker | reproduced, unfiled |
| FB-14 | Only `recv` lacks explicit timeout-0 poll wording. `accept` and EOF are documented | xnats | docs | medium | — | recorded, unfiled |

## Producer review order

1. Check FB-9 on producer head using the standalone Result arm and the
   xwasm validator. The plain Int and rebound controls pass on the pin.
   FB-10 is closed. Check FB-13 against the small two-call script before
   proposing any changes to generic functions.
2. Prioritize FB-1 through FB-5 together. On the locked Darwin arm64 pair
   run `xsht api method:Int.bit_and`, `xsht api api:bytes.pack_le`,
   `xsht api search:pack_float` and `xsht api method:Str.parse_uint`.
   Nonnegative masks work. The float lookup returns only unpacking.
   In a checked script, both endian packers reject −1 for widths 1, 2,
   4 and 8. Unpack an all-FF buffer at those widths to obtain 255, 65535,
   4294967295 and −1. `let small: UInt = 7` succeeds while
   `"18446744073709551615".parse_uint()` returns Err. Use the signed
   Arrow columns, Protobuf field vectors and Wasm linear memory as
   correctness workloads before comparing implementations. H3 cell IDs
   fit signed Int. Its digit loop exercises shifts, not the u64 ceiling.
3. Keep FB-6 and FB-7 separate from numeric work. Review the NATS broker
   ownership model and existing HTTP/2 producer before requesting APIs.
   For FB-8, `xsht api search:tls` lists server acceptance and HTTP
   facilities. The raw client upgrade and PBKDF2 probes remain unresolved.
   FB-11, FB-12 and FB-14 need narrower tooling or documentation review.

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
