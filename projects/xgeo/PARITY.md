# Scoped parity

Frozen first slice: validate a signed integer as an H3 cell ID and extract its resolution, base cell and active digits. H3 uses resolutions 0–15 and 122 base cells. Invalid mode, reserved or high bits, out-of-range base cells, invalid active/unused digits and deleted pentagon subsequences are rejected.

The independent H3 C library at the locked revision was built locally. `reference/check.c` produced valid results for `85184927fffffff`, `80c3fffffffffff`, `81083ffffffffff` and invalid results for their sampled malformed variants, base cell 122, deleted pentagon direction and zero. Native tests match those validity, resolution and base values; `getIndexDigit` matched the five 1 digits for the resolution-5 cell and the zero digit for the resolution-1 pentagon. Negative signed input is tested separately. This small sample is not exhaustive corpus parity.

## Differential corpus and paired decode workload

Build the pinned H3 checkout with `cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF -DENABLE_DOCS=OFF -DENABLE_FORMAT=OFF -DENABLE_LINTING=OFF` and `cmake --build build --target h3`. Verify the two source hashes in the lock. Set `h3` to its absolute build directory and `TMPDIR` to repository scratch. From this lane, using the root XSH pair with prepared caching disabled, run

```sh
cc -std=c11 -Wall -Wextra -Werror -O3 -I"$h3/src/h3lib/include" reference/cells.c "$h3/lib/libh3.a" -o "$TMPDIR/cells"
"$TMPDIR/cells" generate > "$TMPDIR/ids"
"$TMPDIR/cells" < "$TMPDIR/ids" > "$TMPDIR/expected"
xsh reference/inspect.xsh "$TMPDIR/ids" > "$TMPDIR/actual"
cmp "$TMPDIR/expected" "$TMPDIR/actual"
```

The corpus covers all 122 base cells at resolutions 0–15, each with one bit flipped as a second case, plus H3-generated IDs at both poles and either side of the antimeridian. Flips can still produce valid IDs. All 3,968 rows matched, including 1,123 invalid cells. Each valid row reports resolution, base and the decimal digit sequence. Pad the sequence on the left to the resolution to recover leading zeroes. Resolution zero has no digits. Native encoding tests use the four resolution-15 coordinate samples and three earlier IDs.

For the paired comparison, concatenate 26 copies of the ID file. Use identical copies of `reference/inspect.xsh` and `xsht-config.ini` with either the current `src/cell.xsh` or the version at `80a19ba`. Time each process with `/usr/bin/time -l` on macOS, alternating C/old/new and new/old/C for five rounds. Compare every output to the C output. The end-to-end workload includes startup, parsing, decoding and writing all rows. Run `xsht profile reference/inspect.xsh -- "$TMPDIR/ids"` separately.

The rolling divisor removed 51,009 power calculations per corpus. On a busy M5 Max the median paired CPU ratio was 4.14× for baseline over revised XSH. The reference C process still used far fewer instructions. See the performance commit for spread and memory. This comparison covers ID decoding only. Native latitude/longitude conversion, centers, tolerances, neighborhoods and a million-point geometry workload remain open.
