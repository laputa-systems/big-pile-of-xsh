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

The rolling divisor removed 51,009 power calculations per corpus. On a busy M5 Max the median paired CPU ratio was 4.14× for baseline over revised XSH. The reference C process still used far fewer instructions. See the performance commit for spread and memory. This comparison covers ID decoding only. Vertex indexes and a million-point geometry workload remain open.

## Geometry at resolutions 0-15 and great-circle distance

`geo.great_circle_distance_rads`, `_km` and `_m` implement the haversine formula with the same clamping and WGS84 authalic Earth radius (`6371.007180918475` km) as H3. `cell.lat_lng_to_cell(g, resolution)` supports resolutions 0 through 15: it chooses the closest of the 20 icosahedron face centers, projects into face hex2d coordinates scaled by the square root of seven per resolution (rotated for odd resolutions), rounds to IJK, walks up the aperture-7 hierarchy to the base cell lattice, and looks up the base cell and its rotation. Pentagons use H3's rotation that skips the deleted subsequence and its clockwise-offset faces. `CellError.UnsupportedResolution` rejects resolutions below 0 or above 15; `CellError.InvalidLatLng` rejects nonfinite coordinates. `cell.cell_to_lat_lng` accepts a valid ID at any resolution: it walks the digits down from the base cell's home face and IJK position, corrects overage onto the adjacent face (with the pentagon leading-digit rules), and projects back to latitude and longitude. Invalid IDs return `CellError.Invalid`.

Not implemented: vertex indexes, distances between cells, polygon coverage, and batch interfaces. A million-point geometry workload remains unmeasured.

The geometry tables in `src/cell.xsh` are derived data from the pinned H3 source: face centers and class-II axis azimuths from `faceijk.c`, the face-IJK-to-base-cell table with its rotation counts from `baseCells.c`, the pentagon clockwise-offset faces and the base-cell home face-IJK positions (as encoded indices rather than expected coordinates) from `baseCells.c`, and the face-neighbor translations and rotations from `faceijk.c`. The table extraction is a one-time transcription checked by the corpus below; no generator ships. The algorithms follow `faceijk.c`, `h3Index.c`, `coordijk.h`, `vec3d.h`, `latLng.c` and `constants.h`, whose hashes are recorded in `reference.lock.json`. No H3 source or expected center table is in the production path.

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

The oracle accepts the `id lat lng` rows written by `reference/centers.xsh`, requires all 122 base cells exactly once, compares latitude and longitude against `cellToLatLng` within `1e-12` rad each, and requires exact `latLngToCell` roundtrip to the original ID. All 122 centers matched H3 C; worst observed differences were `2.2204460492503131e-16` rad in latitude and `4.4408920985006262e-16` rad in longitude, and all 122 exact roundtrips passed. Native `tests/geo_test.xsh` embeds eight pinned H3 centers at `1e-12` rad tolerance, checks exact native roundtrip through `cell.lat_lng_to_cell` for all 122 base cells, and rejects invalid IDs. The existing 225-point and 65,160-point `lat_lng_to_cell` geometry comparisons still matched H3 C unchanged.

For the edge probe, fix longitude at 60.17832409518123 degrees and
vary latitude from 54.06447398110961 through 54.06447398110969 in
steps of 1e-14 degrees. The original squared-chord sine calculation
differed from H3 at the fifth and sixth points. Deriving the sine
from the rounded cosine matches all nine on Darwin arm64. Other
ties remain sensitive to the platform math library.

## Resolutions 0-15 conversion corpus

`reference/resolutions.c` is a dev-only oracle with four modes against the same built H3 directory as `$h3`. `points` writes a deterministic corpus (xorshift64* seed, so the random points are the same everywhere but the edge points use libm and are exact only on the recorded host). `cells` writes the cells to check centers for. `encode` and `centers` read the rows that `reference/resolutions.xsh` prints for them and compare against H3.

```sh
cc -std=c11 -Wall -Wextra -Werror -O3 -I"$h3/src/h3lib/include" reference/resolutions.c "$h3/lib/libh3.a" -lm -o "$TMPDIR/resolutions"
"$TMPDIR/resolutions" points > "$TMPDIR/points"
xsh reference/resolutions.xsh encode "$TMPDIR/points" > "$TMPDIR/encoded"
"$TMPDIR/resolutions" encode < "$TMPDIR/encoded"
"$TMPDIR/resolutions" cells < "$TMPDIR/points" > "$TMPDIR/cells"
xsh reference/resolutions.xsh centers "$TMPDIR/cells" > "$TMPDIR/centers"
"$TMPDIR/resolutions" centers < "$TMPDIR/centers"
```

`encode` checks each of 1,697 points at every resolution from 0 through 15, 27,152 comparisons of the exact cell ID. The points are the 225-point synthetic grid (both poles, both sides of the antimeridian), 1,000 seeded random points, 32 points at lat ±89.9999 and ±89.999999, the 122 base cell centers (each pentagon also at four 1e-9 degree offsets), and for each of the 30 icosahedron edges the three quarter points with an offset on either side, which puts cell boundaries on face edges and pentagon neighborhoods in play. On x86_64 Alpine (musl 1.2.6) with XSH `79e4386f` all 27,152 comparisons matched, 1,697 rows per resolution with 0 mismatches and no excused row. `vec3_to_face_ijk` calls `Float.acos` where H3 calls `acos`, and `Float.atan` where H3 calls `atan` ([FB-19](FEEDBACK.md#f-01--float-has-no-acos-missing-primitive-low), closed). Until then it used the `atan2` identity, which differed from `acos` by one ulp at `-9.3183519820071758 -137.90090803558115` and put it in `80a1fffffffffff` where H3 returns `8079fffffffffff`. XSH #969 allows one ulp of native inverse trigonometric rounding across platforms, so a platform libm may still differ from this host by one ulp; the comparison is run only on the host above. Raising the random points to 30,697 (`resolutions points 30000`) gave 491,152 comparisons, all matching at every resolution. The edge points use libm and may differ on another libm.

`centers` takes 39,409 cells and compares each center with `cellToLatLng` within 1e-12 rad and requires `latLngToCell` on the native center to return the same cell. The cells are every cell at resolutions 0, 1 and 2 (122, 842, 5,882), every pentagon at all 16 resolutions (192), every pentagon descendant at resolutions 3 and 4, and the cells containing every fourth corpus point at each resolution. The checker prints the counts: 122, 842, 5,882, 3,788 and 24,368 cells at resolutions 0 through 4, and 395 to 412 at each of 5 through 15, 192 of them pentagons. Every center matched with 0 difference in both coordinates (worst observed 0 rad), and every roundtrip was exact. Native `tests/resolution_test.xsh` embeds 40 point-resolution vectors (resolutions 1, 5, 10 and 15) and 12 pentagon centers from the oracle, then checks that every cell through resolution 2, every pentagon at every resolution and every pentagon descendant through resolution 3 roundtrips through its own center.

The native run took 5.6 s of CPU for the 27,152 encodes and 4.4 s for the 39,409 centers on a loaded 32-thread host (about 4,900 and 9,000 conversions per second including startup), with 28 MB and 33 MB peak RSS. Decoding is unchanged by the extension. Five interleaved base/new pairs of the 103,168-ID decode workload (`reference/inspect.xsh` with `cell.xsh` at `b838496` against this change, load average 2.2 to 2.4, outputs identical to the C reference) measured median CPU of 0.97 s and 0.99 s, with pair ratios of 1.04, 0.98, 0.97, 0.99 and 0.99, so no change beyond noise. Median peak RSS rose from 36.1 to 37.8 MB for the larger module, and the 3,968-ID run from 25.8 to 27.0 MB at 0.04 s of CPU either way. The existing resolution-0 comparisons (225 and 65,160 points, 122 centers, 3,968 decode IDs) still match unchanged, and the base-cell center worst difference fell from 4.4e-16 rad to 0 after the vector normalization copied H3's reciprocal multiply.

## Neighbors, disks and rings

`src/grid.xsh` implements `neighbors`, `are_neighbors` (`areNeighborCells`), `grid_rings` (`gridDiskDistances`, one list per distance), `grid_disk` and `grid_ring`. It walks outward ring by ring with H3's safe neighbor step for every cell, pentagon or not, so it has no `E_PENTAGON` failures. H3's faster spiral walk (`gridDiskUnsafe`) is not ported. The base cell neighbor and rotation tables come from `baseCells.c` and the digit step tables from `algos.c`.

`reference/topology.sh` compares it with `reference/grid.c`. H3 does not specify an order, so each ring is sorted by ID and the outputs must then be byte-identical. On x86_64 Linux with `fefd5975` and a `musl-gcc` H3 all 229,227 rows matched:

- 60,290 disks holding 643,617 cells. Distance 1 for all 48,008 cells at resolutions 0 through 3, answered by `neighbors`. Distance 2 for every descendant two levels below each pentagon down to resolution 15, distance 5 around all 180 pentagons at resolutions 1 through 15 and distance 4 around their neighbors. Distances 0 to 3 for 200 seeded random cells at each of resolutions 1 through 15, and distance 3 for a seeded point on each of the 30 icosahedron edges at every resolution. Points at the poles and the antimeridian, and distances 12, 40 and 60. 2,602 disks are smaller than a full one because of a pentagon and 123 cover the whole grid.
- 32,446 pairs of valid cells, 10,205 of them neighbors, including each cell with itself, cells two steps away and cells of different resolutions.
- Rejected input: 400 cells with a bit flipped, five fixed invalid patterns, negative distances and distances over the limit.

**Errors.** A negative distance is `CellError.InvalidDistance` (`E_DOMAIN`) and comes before the cell check, as in H3. An invalid cell is `Invalid`; H3 does not check it and may return success or an error. Cells of different resolutions give `ResolutionMismatch`. Distances over 576 give `TooManyCells`, a native limit that keeps a result under a million cells.

**Where H3 disagrees with itself.** `gridRing` returns 72 entries with 61 different cells for the ring at distance 12 around `8108bffffffffff`, where `gridDiskDistances` finds 50. Its fast walk goes around the globe without touching a pentagon and closes on itself. In a separate C sweep this happened for 48 of the 842 resolution-1 cells, only at distance 12, and for no cell at resolution 0 up to distance 6, resolution 2 up to 20, or every seventh cell of resolution 3 up to 12. `grid_ring` follows `gridDiskDistances`. The checker accepts a `gridRing` difference only when `gridRing` repeats a cell, and prints how often: 4 rings here.

**Negative controls.** Each change below makes `cmp` fail: always turning counterclockwise out of the deleted direction (4,267 rows), ignoring the clockwise-offset faces (254), skipping the turn at a deleted base cell edge (536), and letting a resolution-0 pentagon step in its deleted direction (12). The last was a real defect in the first draft: `neighbors` listed one cell twice, and the comparison missed it until distance 1 went through `neighbors`.

The native side took 28 s of CPU and 51 MB peak RSS on a shared 4-core VM. One disk at resolution 10 took 0.6 s for distance 60 (10,981 cells), 3.0 s for 120 (43,561) and 10.2 s for 240 (173,521 cells, 41 MB), single runs including startup. That is about 17,000 cells per second.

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
