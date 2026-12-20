# Scoped parity

Frozen first slice: validate a signed integer as an H3 cell ID and extract its resolution, base cell and active digits. H3 uses resolutions 0–15 and 122 base cells. Invalid mode, reserved or high bits, out-of-range base cells, invalid active/unused digits and deleted pentagon subsequences are rejected.

The independent H3 C library at the locked revision was built locally. `reference/check.c` produced valid results for `85184927fffffff`, `80c3fffffffffff`, `81083ffffffffff` and invalid results for their sampled malformed variants, base cell 122, deleted pentagon direction and zero. Native tests match those validity, resolution and base values; `getIndexDigit` matched the five 1 digits for the resolution-5 cell and the zero digit for the resolution-1 pentagon. Negative signed input is tested separately. This small sample is not exhaustive corpus parity.

H0 remains open: coordinate vectors at poles and antimeridian, numeric and storage probes, baseline and measured performance are not established. H1 remains open: ID encoding, latitude/longitude conversion, center coordinates, differential geometry, tolerances and broader malformed cases are not implemented or proved. No producer finding is claimed.
