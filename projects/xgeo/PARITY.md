# Scoped parity

Frozen first slice: validate a signed integer as an H3 cell ID and extract its resolution, base cell and active digits. H3 uses resolutions 0–15 and 122 base cells. Invalid mode, reserved or high bits, out-of-range base cells, invalid active/unused digits and deleted pentagon subsequences are rejected.

The independent H3 C library at the locked revision was built locally. `reference/check.c` produced valid results for `85184927fffffff`, `80c3fffffffffff`, `81083ffffffffff` and invalid results for their sampled malformed variants, base cell 122, deleted pentagon direction and zero. Native tests match those validity, resolution and base values; `getIndexDigit` matched the five 1 digits for the resolution-5 cell and the zero digit for the resolution-1 pentagon. Negative signed input is tested separately. This small sample is not exhaustive corpus parity.

## Differential corpus and paired decode workload

Build the pinned H3 checkout with `cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF -DENABLE_DOCS=OFF -DENABLE_FORMAT=OFF -DENABLE_LINTING=OFF` and `cmake --build build --target h3`. Verify the listed source hashes in the lock. Set `h3` to its absolute build directory and `TMPDIR` to repository scratch. From this lane, using the root XSH pair with prepared caching disabled, run

```sh
cc -std=c11 -Wall -Wextra -Werror -O3 -I"$h3/src/h3lib/include" reference/cells.c "$h3/lib/libh3.a" -o "$TMPDIR/cells"
"$TMPDIR/cells" generate > "$TMPDIR/ids"
"$TMPDIR/cells" < "$TMPDIR/ids" > "$TMPDIR/expected"
xsh reference/inspect.xsh "$TMPDIR/ids" > "$TMPDIR/actual"
cmp "$TMPDIR/expected" "$TMPDIR/actual"
```

The corpus covers all 122 base cells at resolutions 0–15, each with one bit flipped as a second case, plus H3-generated IDs at both poles and either side of the antimeridian. Flips can still produce valid IDs. All 3,968 rows matched, including 1,123 invalid cells. Each valid row reports resolution, base and the decimal digit sequence. Pad the sequence on the left to the resolution to recover leading zeroes. Resolution zero has no digits. Native encoding tests use the four resolution-15 coordinate samples and three earlier IDs.

For the paired comparison, concatenate 26 copies of the ID file. Use identical copies of `reference/inspect.xsh` and `xsht-config.ini` with either the current `src/cell.xsh` or the version at `80a19ba`. Time each process with `/usr/bin/time -l` on macOS, alternating C/old/new and new/old/C for five rounds. Compare every output to the C output. The end-to-end workload includes startup, parsing, decoding and writing all rows. Run `xsht profile reference/inspect.xsh -- "$TMPDIR/ids"` separately.

The rolling divisor removed 51,009 power calculations per corpus. On a busy M5 Max the median paired CPU ratio was 4.14× for baseline over revised XSH. The reference C process still used far fewer instructions. See the performance commit for spread and memory. This comparison covers ID decoding only. Native boundaries, neighborhoods and a million-point geometry workload remain open.

## Resolution-0 geometry and great-circle distance

`geo.great_circle_distance_rads`, `_km` and `_m` implement the haversine formula with the same clamping and WGS84 authalic Earth radius (`6371.007180918475` km) as H3. `cell.lat_lng_to_cell` supports resolution 0 only: it chooses the closest of the 20 icosahedron face centers, projects into face hex2d and IJK coordinates, and looks up the base cell in the resolution-0 table. `CellError.UnsupportedResolution` rejects every nonzero resolution; `CellError.InvalidLatLng` rejects nonfinite coordinates. `cell.cell_to_lat_lng` accepts valid resolution-0 IDs and projects the base cell's home face-IJK position back to latitude and longitude; invalid IDs return `CellError.Invalid` and valid nonzero-resolution IDs return `CellError.UnsupportedResolution`. Resolutions 1-15 conversion, boundaries, neighborhoods and a million-point geometry workload remain unimplemented or unqualified.

The geometry tables in `src/cell.xsh` are derived data from the pinned H3 source: face centers and class-II axis azimuths from `faceijk.c`, the resolution-0 face-IJK-to-base-cell table from `baseCells.c`, and the base-cell home face-IJK positions from `baseCells.c` as encoded indices rather than expected coordinates. Their source hashes and the parsing algorithm's `coordijk.h`, `vec3d.h`, `latLng.c` and `constants.h` hashes are recorded in `reference.lock.json`. No H3 source or expected center table is in the production path.

Using the same built H3 directory as `$h3`, compile and compare the synthetic and dense grids:

```sh
cc -std=c11 -Wall -Wextra -Werror -O3 -I"$h3/src/h3lib/include" reference/geometry.c "$h3/lib/libh3.a" -lm -o "$TMPDIR/geometry"
"$TMPDIR/geometry" generate > "$TMPDIR/points"
"$TMPDIR/geometry" < "$TMPDIR/points" > "$TMPDIR/expected"
xsh reference/geometry.xsh "$TMPDIR/points" > "$TMPDIR/actual"
cmp "$TMPDIR/expected" "$TMPDIR/actual"
"$TMPDIR/geometry" grid > "$TMPDIR/grid"
"$TMPDIR/geometry" < "$TMPDIR/grid" > "$TMPDIR/grid-expected"
xsh reference/geometry.xsh "$TMPDIR/grid" > "$TMPDIR/grid-actual"
cmp "$TMPDIR/grid-expected" "$TMPDIR/grid-actual"
"$TMPDIR/geometry" distances > "$TMPDIR/distances"
```

The 225-point synthetic grid covers both poles, all four hemisphere quadrants and either side of the antimeridian; all 225 resolution-0 IDs matched H3 C. The dense 1-degree grid matched all 65,160 IDs. The ten distance pairs printed by `distances` cover zero, quarter-turn, pole-to-pole, antipodal, near-antimeridian and oblique cases; native radians, kilometers and meters agreed with H3 C within `1e-12` rad, `1e-9` km and `1e-6` m (worst observed differences under 6e-16 rad, 4e-12 km and 4e-9 m). `tests/geo_test.xsh` embeds twenty of the synthetic cells and all ten distance pairs, plus unsupported-resolution and nonfinite-coordinate regressions.

For resolution-0 cell centers, compile and run the standalone dev-only oracle against the same built H3 directory:

```sh
cc -std=c11 -Wall -Wextra -Werror -O3 -I"$h3/src/h3lib/include" reference/centers.c "$h3/lib/libh3.a" -lm -o "$TMPDIR/centers"
"$TMPDIR/centers" generate > "$TMPDIR/center-ids"
xsh reference/centers.xsh "$TMPDIR/center-ids" > "$TMPDIR/center-actual"
"$TMPDIR/centers" < "$TMPDIR/center-actual"
```

The oracle accepts the `id lat lng` rows written by `reference/centers.xsh`, requires all 122 base cells exactly once, compares latitude and longitude against `cellToLatLng` within `1e-12` rad each, and requires exact `latLngToCell` roundtrip to the original ID. All 122 centers matched H3 C; worst observed differences were `2.2204460492503131e-16` rad in latitude and `4.4408920985006262e-16` rad in longitude, and all 122 exact roundtrips passed. Native `tests/geo_test.xsh` embeds eight pinned H3 centers at `1e-12` rad tolerance, checks exact native roundtrip through `cell.lat_lng_to_cell` for all 122 base cells, and rejects invalid and nonzero-resolution IDs. The existing 225-point and 65,160-point `lat_lng_to_cell` geometry comparisons still matched H3 C unchanged.

For the edge probe, fix longitude at 60.17832409518123 degrees and
vary latitude from 54.06447398110961 through 54.06447398110969 in
steps of 1e-14 degrees. The original squared-chord sine calculation
differed from H3 at the fifth and sixth points. Deriving the sine
from the rounded cosine matches all nine on Darwin arm64. Other
ties remain sensitive to the platform math library.

## Runtime benchmark

From the repository root run `dev/bench` for five process samples each at
3,968 and 103,168 IDs. The checked-in `reference/ids.txt` is generated by
the C program above. Input and both output SHA-256 values are checked.
The larger output is 26 concatenated copies of the C reference. On Darwin
use the system time utility, on Linux install GNU time. Divide the printed
row count by elapsed seconds for observed process throughput. RSS units
are bytes on Darwin and KiB on GNU time. A separate pinned `xsht runtime-stats` run reports allocation traffic.

To compare another **admitted** implementation, pass its absolute executable
path as the only argument. It must accept `reference/inspect.xsh INPUT`
from this lane directory and `fixtures/encode.xsh COPIES` from xarrow,
xgrpc, xpg and xwasm, and produce identical rows for all five workloads. Runs alternate
order. Record the candidate digest and mode separately. No native compiler
is assumed. Use the Buildlib `performance` profile for a pass/fail check,
and the direct command for individual samples.
