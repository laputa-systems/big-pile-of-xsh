# Scoped parity

**Accepted 2026-12-25 on XSH `93f6b993`; from here on maintained on demand.** Core: the functions named in the README. Local use: `examples/aggregate.xsh` counts points per cell. Limits: Vertex and edge indexes, local IJ coordinates, areas and batch interfaces stay out.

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

The rolling divisor removed 51,009 power calculations per corpus. On a busy M5 Max the median paired CPU ratio was 4.14× for baseline over revised XSH. The reference C process still used far fewer instructions. See the performance commit for spread and memory. This comparison covers ID decoding only.
## Geometry at resolutions 0-15 and great-circle distance

`geo.great_circle_distance_rads`, `_km` and `_m` implement the haversine formula with the same clamping and WGS84 authalic Earth radius (`6371.007180918475` km) as H3. `cell.lat_lng_to_cell(g, resolution)` supports resolutions 0 through 15: it chooses the closest of the 20 icosahedron face centers, projects into face hex2d coordinates scaled by the square root of seven per resolution (rotated for odd resolutions), rounds to IJK, walks up the aperture-7 hierarchy to the base cell lattice, and looks up the base cell and its rotation. Pentagons use H3's rotation that skips the deleted subsequence and its clockwise-offset faces. `CellError.UnsupportedResolution` rejects resolutions below 0 or above 15; `CellError.InvalidLatLng` rejects nonfinite coordinates. `cell.cell_to_lat_lng` accepts a valid ID at any resolution: it walks the digits down from the base cell's home face and IJK position, corrects overage onto the adjacent face (with the pentagon leading-digit rules), and projects back to latitude and longitude. Invalid IDs return `CellError.Invalid`.

Not implemented, because the roadmap does not ask for them: vertex and directed edge indexes and batch interfaces.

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

### The reference libm

Points on a cell edge follow the last bit of `acos` and `atan`, so the reference has to use the same libm as the runtime. The Linux XSH release links a musl libm. Against H3 built with `musl-gcc` 1.2.4 on an x86_64 Ubuntu host, all 27,152 comparisons and both resolution-0 corpora match. Against the same source built with glibc 2.39, 27,136 match. The other 16 are points on icosahedron edges, 5 at resolution 0, 4 each at 4 and 6, and 3 at 8, where the glibc build picks the neighbouring cell. `dev/oracle` therefore builds H3 with `musl-gcc` on Linux, and nothing is excused. The musl package of a distribution that builds for x86-64-v3 or arm64 fuses multiplications and additions, which moved 15 of those edge points on the hosted x86-64 runner, so the hosted comparison builds H3 in Alpine 3.20 with `-ffp-contract=off`. There every row matches on x86-64 and on arm64; arm64 picks slightly different edge points, which gives 39,413 cells for the center check instead of 39,409. On a Mac both sides use Apple's libm; Clang fuses on arm64 unless told not to, which moved 18 of the edge points, so H3 is built with `-ffp-contract=off` there as well. Clang also turns the sine and cosine of one angle into a call of Apple's `__sincos_stret`, while XSH calls `sin` and `cos`, so H3 is built with `-fno-builtin-sin -fno-builtin-cos` too. The `cc` commands in this file have the same need: on Linux configure H3 with `CC=musl-gcc` and read `cc` as `musl-gcc -static`.

## Hierarchy

`src/hierarchy.xsh` implements `cellToParent`, `cellToChildren`, `cellToChildrenSize`, `cellToCenterChild`, `cellToChildPos` and `childPosToCell`. With the built H3 directory as `$h3`, run from this lane:

```sh
CC=musl-gcc reference/topology.sh "$h3" "$TMPDIR/topology"
```

It compiles `reference/hierarchy.c` against H3, writes a query file, answers it once with H3 and once with `reference/hierarchy.xsh`, and requires both outputs to be byte-identical. It does the same for the sections that follow. The native side answers each query file in 32 pieces, `JOBS` (4 by default) at a time, and the script prints the seconds each part took. On x86_64 Linux with `fefd5975` and `musl-gcc` all 3,178,980 rows matched:

- 9,213 IDs, each at the 18 resolutions -1 through 16 for the parent, children count, center child and child position. The IDs are all 122 base cells, all 192 pentagons, every direct child of every pentagon above resolution 15, 244 seeded random valid cells per resolution (two on each base cell, some with leading zeros so that pentagon descendants occur at depth), each of those with one random bit flipped, and 11 hand-picked invalid patterns: zero, all ones, the high bit, base cells 122 and 127, a deleted pentagon direction, unused digits in use and a directed edge.
- 2,911 child lists holding 3,086,030 children in order: every base cell down to resolution 3, every pentagon three levels down, one pentagon and one hexagon six levels down, one hexagon seven levels down (823,543 cells) and random cells one and two levels down.
- 80,826 child positions, including -1, the first, the last, the count itself and the 64-bit extremes, for every resolution from the parent to 15.

**Errors.** H3 checks the resolution argument first and never checks the cell, so 75,689 of these answers are ones where H3 returned success for an invalid cell. The comparison applies one rule: a resolution error H3 reports comes first, then `invalid` where `isValidCell` is false, then the H3 result. Two native answers have no H3 error behind them. `cellToChildren` returns success and writes nothing for an unusable resolution, where the native function returns the error of `cellToChildrenSize`. Lists over 1,000,000 cells return `TooManyCells`; in H3 the caller allocates.

**Negative control.** Removing the pentagon check from the child loop makes `cmp` stop at line 2,276 of the output.

The native side took 18 s of CPU and 155 MB peak RSS for the whole file on a shared 4-core VM; it includes printing 70 MB and holding one list of 823,543 cells. H3 took 0.8 s. The goldens in `tests/hierarchy_test.xsh` are copied from the H3 output of this run.

## Cell boundaries

`cell.cell_to_boundary` implements `cellToBoundary`: the vertices in radians, counterclockwise, in H3's order, with the extra vertex H3 inserts where a side of an odd-resolution cell crosses an icosahedron edge. `reference/topology.sh` also runs this comparison. `reference/boundary.c` chooses the cells and then reads the native rows. It requires H3's cell order, vertex count and vertex order, each vertex within 1e-12 rad, and `invalid` exactly where `isValidCell` is false.

On x86_64 Linux with `fefd5975` and a `musl-gcc` H3, 82,076 rows passed: 295 invalid IDs and 502,218 vertices, every one with the same latitude and longitude bits as H3. The cells are all 48,008 at resolutions 0 through 3, every descendant two levels below each pentagon at resolutions 2 through 13, the cells at all 16 resolutions around 720 seeded points on the 30 icosahedron edges, nine points at the poles and the antimeridian, 1,000 seeded random points, and 500 random cells with one bit flipped. By vertex count: 483 with 5, 71,626 with 6, 7,769 with 7, 1,683 with 8 and 220 with 10. H3 produced no 9.

**Tolerance.** On this host the difference is zero, so the tolerance only matters where the XSH runtime and the H3 build use different math libraries. 1e-12 rad is 6.4 micrometers. H3 itself places a corner shared by two neighboring cells up to 1.2e-15 rad apart, and the shortest side in the corpus is 2.5e-8 rad. 1e-12 leaves room for library rounding and is still 24,000 times smaller than any side. Distance is measured between points, not between longitudes, so the poles and the antimeridian need no exception.

**Negative controls.** Setting the almost-equal threshold to zero gives cell `870800011ffffff` 8 vertices where H3 has 7. Changing the one-third grid scale in its eleventh digit moves a vertex of `86080008fffffff` by 1.4e-11 rad. The checker rejects both. Removing H3's other guard, which skips a crossing when the previous vertex lies on a face edge, changes nothing in this corpus because the almost-equal test catches the same cells.

The native side took 30 s of CPU and 54 MB peak RSS on a shared 4-core VM, about 2,800 cells per second.

## Neighbors, disks and rings

`src/grid.xsh` implements `neighbors`, `are_neighbors` (`areNeighborCells`), `grid_rings` (`gridDiskDistances`, one list per distance), `grid_disk` and `grid_ring`. It walks outward ring by ring with H3's safe neighbor step for every cell, pentagon or not, so it has no `E_PENTAGON` failures. H3's faster spiral walk (`gridDiskUnsafe`) is not ported. The base cell neighbor and rotation tables come from `baseCells.c` and the digit step tables from `algos.c`.

`reference/topology.sh` compares it with `reference/grid.c`. H3 does not specify an order, so each ring is sorted by ID and the outputs must then be byte-identical. On x86_64 Linux with `fefd5975` and a `musl-gcc` H3 all 229,227 rows matched:

- 60,290 disks holding 643,617 cells. Distance 1 for all 48,008 cells at resolutions 0 through 3, answered by `neighbors`. Distance 2 for every descendant two levels below each pentagon down to resolution 15, distance 5 around all 180 pentagons at resolutions 1 through 15 and distance 4 around their neighbors. Distances 0 to 3 for 200 seeded random cells at each of resolutions 1 through 15, and distance 3 for a seeded point on each of the 30 icosahedron edges at every resolution. Points at the poles and the antimeridian, and distances 12, 40 and 60. 2,602 disks are smaller than a full one because of a pentagon and 123 cover the whole grid.
- 32,446 pairs of valid cells, 10,205 of them neighbors, including each cell with itself, cells two steps away and cells of different resolutions.
- Rejected input: 400 cells with a bit flipped, five fixed invalid patterns, negative distances and distances over the limit.

**Errors.** A negative distance is `CellError.InvalidDistance` (`E_DOMAIN`) and comes before the cell check, as in H3. An invalid cell is `Invalid`; H3 does not check it and may return success or an error. Cells of different resolutions give `ResolutionMismatch`. Distances over 576 give `TooManyCells`, a native limit that keeps a result under a million cells.

**Where H3 disagrees with itself.** `gridRing` returns 72 entries with 61 different cells for the ring at distance 12 around `8108bffffffffff`, where `gridDiskDistances` finds 50. Its fast walk goes around the globe without touching a pentagon and closes on itself. In a separate C sweep of all 842 resolution-1 cells through distance 20, it repeated cells for 48 of them at distance 12, 128 at 13, 248 at 14, 128 at 15 and 48 at 16, and at no other distance. No ring there differed from `gridDiskDistances` without a repeat. The sweep found no repeat at resolution 0 up to distance 6, at resolution 2 up to 20, or for every seventh cell of resolution 3 up to 12. `grid_ring` follows `gridDiskDistances`. The checker accepts a `gridRing` difference only when `gridRing` repeats a cell, and prints how often: 4 rings here.

**Negative controls.** Each change below makes `cmp` fail: always turning counterclockwise out of the deleted direction (4,267 rows), ignoring the clockwise-offset faces (254), skipping the turn at a deleted base cell edge (536), and letting a resolution-0 pentagon step in its deleted direction (12). The last was a real defect in the first draft: `neighbors` listed one cell twice, and the comparison missed it until distance 1 went through `neighbors`.

The native side took 28 s of CPU and 51 MB peak RSS on a shared 4-core VM. One disk at resolution 10 took 0.6 s for distance 60 (10,981 cells), 3.0 s for 120 (43,561) and 10.2 s for 240 (173,521 cells, 41 MB), single runs including startup. That is about 17,000 cells per second, so the largest distance, 576 (997,057 cells), takes about a minute: 56 s of CPU, 85 s elapsed on the busy machine and 122 MB in one run.

## Distances and paths

`src/distance.xsh` implements `gridDistance` and `gridPathCells`. `reference/topology.sh` compares it with `reference/distance.c`. Paths are compared in H3's order. On x86_64 Linux with `fefd5975` and a `musl-gcc` H3 all 113,553 rows matched: 68,882 distances (longest 3,927,521) and 44,217 pairs without one, 54,012 paths with 472,345 cells, 22 paths H3 refuses, 0 over the native limit.

The pairs are every pair of base cells, every pair within two steps of each pentagon at resolutions 1 through 15, seeded pairs in and around the pentagons' base cells, seeded pairs all over the globe at every resolution, and pairs at the poles and the antimeridian. Rejected input is a cell with a bit flipped, five fixed invalid patterns and cells of two resolutions.

**Errors.** `Undefined` is H3's `E_FAILED`: the base cells are not adjacent, or a pentagon lies between the cells. An invalid cell is `Invalid`, which H3 does not check. H3 has one more error, `E_PENTAGON`, for a path through a pentagon's gap; the port maps it to `PentagonDistortion`. No pair here produces it. `distance search 1000000`, a mode of the program built from `reference/distance.c`, draws seeded pairs within 0.5 rad of a pentagon at resolutions 1 through 6 and asks H3 for their paths: 1,000,000 paths and 15 refusals, all `E_FAILED`, in 20 s. `reference/topology.sh` runs the first 250,000 and compares the 4 pairs refused there. Eight more pairs H3 refuses, from an earlier search that was not kept, are fixed in the corpus. The 1,000,000 cell limit is native and no pair here reaches it.

**Negative control.** `reference/negative.sh WORK_DIR`, run after `reference/topology.sh` with the same work directory, changes a copy of the lane and answers every 17th pair, 6,680 rows. Turning one 5 to 0 in the table of pentagon turns changes 153 of them. The control also has a limit: for at least six of the nine 5s in those tables, no distance in the whole corpus changes when that one becomes 0. For these entries the evidence is that all four tables equal the ones in `localij.c`, number by number.

## Compaction and polygon coverage

`src/compact.xsh` implements `compactCells` and `uncompactCells`, and `src/polygon.xsh` implements `polygonToCellsExperimental` in its default mode, cell centers in the polygon. `reference/topology.sh` compares both with `reference/coverage.c`. H3 does not specify an order for compacted cells or polygon cells, so those are sorted. Uncompacted cells keep H3's order. All 5,624 rows matched: 1,789 sets with 236,902 cells compacted, 525 uncompacted to 1,097,956 cells, 48 unusable sets H3 accepts, 2,558 polygons (1,209 with holes, 197 without cells) covering 635,971 cells, 106 polygons over the limit and 246 refused.

- **Sets.** Whole and incomplete families one to three levels below every pentagon and ten random cells at each resolution, in random order; disks around pentagons and random cells; the whole globe at resolutions 0 through 3; the compacted disks expanded again.
- **Polygons.** At every resolution: star-shaped loops of 3 to 14 vertices, winding both ways, with and without two holes, around all 12 pentagons, 40 random points, points on the antimeridian and points near the poles; loops whose vertices are cell centers; a loop of 300 vertices; a hole larger than its polygon; loops with no vertex, one, two, or no area. Boxes up to 180 degrees wide at resolutions 0 through 4, and the San Francisco polygon from H3's tests at 5 through 10. Loops across the antimeridian that stop just short of longitude 0, touch it or pass it, as polygon and as hole, at 0 through 2. 240 seeded tangles of 3 to 7 vertices on a grid of ten degrees, with up to two holes, at 0 through 2.

**A second H3 algorithm.** The native code follows `polygonToCellsExperimental`, which goes down from the base cells. The older `polygonToCells` traces the outline and floods inward from it. The older one gave the same cells for 2,499 polygons, returned `E_FAILED` for 20, and its size estimate rejects a loop without extent, which is the other 32. For 7 polygons it missed 15 cells and added none. The cause is its trace: it interpolates longitudes from one vertex to the next without regard to the antimeridian, so a side from 170 to -170 degrees is traced the long way through 0. Cells inside that touch no traced cell and no other cell found are never reached. In a separate fuzz run the two disagreed on 15 of 1,346 polygons, always because `polygonToCells` missed cells and always with a side across the antimeridian. On the 8 of these that the native code accepts, splitting those sides at 180 degrees made `polygonToCells` agree. The checker allows a difference only for such a polygon and only for missing cells.

**Brute-force containment.** At resolutions 0 through 3 `reference/coverage.c` also tests every cell center of the globe against the loops by even-odd counting, without H3's polygon code. It agrees with `polygonToCellsExperimental`, and so with the native code, for all 734 polygons there, including the 7 above. It skips 361 centers that lie within 1e-9 rad of a side.

**Loops that reach both 180 and 0 degrees.** A loop that crosses the antimeridian and also touches or crosses longitude 0 returns `InvalidPolygon`, as polygon or as hole. H3 accepts it and returns success with wrong cells: it keeps such a loop in longitudes from 0 to 360 degrees, where it does not fit. For the box from 170 degrees east across the antimeridian to 0, between 0 and 30 north, H3 returns no cell at resolution 1 where 109 centers lie inside. Of the 58 such polygons in the corpus, containment finds H3's cells wrong for 39. For the others, most of them small polygons far from the hole in question, H3 happens to be right and the native code still refuses. Ending the box 1e-9 degrees short of 0 is accepted and matches. To cover such an area, split it at a meridian.

**Errors.** H3 leaves some input unchecked. An invalid cell is `Invalid`, cells of several resolutions `ResolutionMismatch` and any repeated cell `DuplicateCell`; H3 returned success for 48 of these sets. H3 documents that it does not support a loop around a pole and returns cells anyway; the native function returns `InvalidPolygon`. It also returns `InvalidLatLng` for vertices off the sphere, and `TooMuchWork` when the cells examined times (vertices + 100) pass 20,000,000. The last limit is native and only a unit test covers it. Holes without a vertex are dropped before the search and cost nothing after that.

**Negative controls.** `reference/negative.sh` answers every 11th row, 512 in all. Treating a pentagon as having seven children changes 94, not stretching a cell's box to hold its descendants changes 10, not stepping off a vertex level with the tested point changes 10, and accepting loops that reach both 180 and 0 degrees changes 9.

## Aggregation example

`examples/aggregate.xsh` reads points, counts them per cell and sums the counts per parent cell. `reference/aggregate.c` writes 20,000 synthetic points, in clusters that include both poles, the antimeridian and a pentagon, and computes the same rows with H3, taking the parents from the cells and not from the counts. The outputs were byte-identical at resolutions 9 and 5 (23,400 rows), 15 and 0 (20,122), 4 and 4 and 0 and 0 (244). At 9 and 5 the native run took 4.2 s of CPU.

The same comparison with more points, at 9 and 5 on Threadripper (Alpine x86_64) with XSH
`93f6b993`, one run each on a busy host:

| Points | Rows, identical to H3 | XSH, user time | Peak RSS | H3 C, user time |
| ---: | ---: | ---: | ---: | ---: |
| 100,000 | 99,028 | 17.5 s | 60 MB | 0.14 s |
| 1,000,000 | 832,872 | 147.8 s | 338 MB | 1.81 s |

That is about 0.15 ms a point. The time grows with the points, and the memory with the points and
occupied cells, because the script reads the whole file. To repeat it, build H3 and
`reference/aggregate.c` as `dev/oracle xgeo` does and pass the number of points to `generate`.

## Cost per item

Guest instructions counted by callgrind with `bench/cost.xsh` at resolution 9, as the difference between two sizes. "Before" is the code at `41f4341`.

| Work | Before | Now |
|---|---:|---:|
| Point to cell | 2,080,000 | 1,166,000 |
| Cell to center | 1,296,000 | 684,000 |
| Disk, distance 1 to 3, per cell | not measured | 313,000 |
| Polygon, 96 to 1,071 cells, per cell | none | 773,000 |

The gain comes from walking the digits on two axes instead of three, which needs no normalizing call at each resolution. A polygon costs less per cell as it grows, because whole coarse cells inside it need no test: 107,051 cells took 1.8 s of CPU.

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
