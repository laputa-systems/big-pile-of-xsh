# xgeo

Native XSH encoding, decoding and validation of H3 cell IDs. `cell.decode` accepts a nonnegative signed `Int` holding the 64-bit H3 cell bit pattern and returns the resolution, base cell and active digits, or `CellError.Invalid`. `cell.encode` takes the decoded `Cell` and returns its integer ID, rejecting mismatched resolutions, invalid base cells, out-of-range digits and deleted pentagon paths. Valid H3 cells have their high bit clear, so they fit in `Int`. Work is bounded to 15 digits. This is an initial slice, not H1 acceptance: coordinate conversion and cell centers are not implemented.

From this directory, use the root admitted XSH tools and run `xsht check .`, `xsht lint .`, `xsht fmt --check .`, and `xsh ../../dev/test.xsh`. See `PARITY.md` for evidence and gaps.

To reproduce the dev-only reference comparison, check out H3 at the commit in `reference.lock.json` under `../../.work/tmp/h3`, configure and build it with CMake, then compile `reference/check.c` against its generated include directory and static library. Its output lists ID, validity, resolution, base cell and active digits; compare the tested fields with `tests/cell_test.xsh`. The reference is not a production dependency.
