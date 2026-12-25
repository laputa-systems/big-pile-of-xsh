# xgeo

Native XSH encoding, decoding and validation of H3 cell IDs. `cell.decode` accepts a nonnegative signed `Int` holding the 64-bit H3 cell bit pattern and returns the resolution, base cell and active digits, or `CellError.Invalid`. `cell.encode` takes the decoded `Cell` and returns its integer ID, rejecting mismatched resolutions, invalid base cells, out-of-range digits and deleted pentagon paths. Valid H3 cells have their high bit clear, so they fit in `Int`. Work is bounded to 15 digits.

`geo` provides radian `LatLng` coordinates, degree conversion and spherical great-circle distance in radians, kilometers and meters using H3's WGS84 authalic Earth radius. `cell.lat_lng_to_cell(g, resolution)` converts a radian coordinate to its H3 cell at any resolution from 0 through 15, and `cell.cell_to_lat_lng` converts a valid cell ID at any resolution to its center, both including pentagons and cells that cross icosahedron faces. Resolutions outside 0-15 return `CellError.UnsupportedResolution`, nonfinite coordinates return `CellError.InvalidLatLng`, and invalid IDs return `CellError.Invalid`. The tables are derived from the pinned H3 reference.

`cell.cell_to_boundary` returns the 5 to 10 vertices of a cell in radians, counterclockwise in H3's order, including the extra vertices where a side crosses an icosahedron edge.

`hierarchy` provides `cell_to_parent`, `cell_to_children`, `cell_to_children_size`, `cell_to_center_child`, `cell_to_child_pos` and `child_pos_to_cell` for resolutions 0 through 15, with children in H3 order and pentagons' missing child skipped. `cell_to_children` returns at most 1,000,000 cells (`CellError.TooManyCells`). `child_pos_to_cell` reaches any child without listing them. Resolution errors follow H3: `CellError.UnsupportedResolution` for its `E_RES_DOMAIN` and `CellError.ResolutionMismatch` for `E_RES_MISMATCH`. H3 does not check the cell in these functions; `hierarchy` returns `CellError.Invalid` for one that is not valid. `cell.is_pentagon` reports whether a valid cell is a pentagon.

`grid` provides `neighbors`, `are_neighbors`, `grid_rings` (one list of cells per distance), `grid_disk` and `grid_ring` at every resolution, including across pentagons. Distances run from 0 through 576; a disk of 576 holds 997,057 cells and takes about a minute. The order within a ring is not specified, as in H3.

`distance` provides `grid_distance` and `grid_path`. H3 defines them only between cells whose base cells are equal or adjacent, and not for every pair near a pentagon. Those pairs return `CellError.Undefined`, as do the few paths H3 cannot lay out although it knows the distance. A path holds at most 1,000,000 cells.

`compact` provides `compact_cells`, which replaces whole families of children with their parent, and `uncompact_cells`. The input to `compact_cells` must be valid, distinct (`DuplicateCell`) and of one resolution (`ResolutionMismatch`). Lists hold at most 1,000,000 cells.

`polygon.polygon_to_cells(polygon, resolution, max_cells)` returns the cells whose centers lie in a polygon with holes, in ascending order. It gives `TooManyCells` when there are more than `max_cells`, which may be at most 1,000,000. Polygons may cross the antimeridian. As in H3, a side spans less than 180 degrees of longitude and sides are straight in latitude and longitude. A loop around a pole returns `InvalidPolygon`, and so does one that crosses the antimeridian and also touches or crosses longitude 0, for which H3 returns wrong cells. Split such an area at a meridian. A vertex outside latitude 90 or longitude 180 degrees returns `InvalidLatLng`, and a polygon that needs too much searching `TooMuchWork`. H3's other containment modes (full and overlapping) are not implemented.

`examples/aggregate.xsh` counts points per cell and rolls the counts up to a coarser resolution:

```sh
xsh examples/aggregate.xsh count POINTS 9 5
```

`POINTS` holds a latitude and a longitude in degrees on each line. The output has one `resolution cell count` row for each occupied cell, first at resolution 9 and then at 5.

Not implemented: vertex and directed edge indexes, local IJ coordinates, cells to polygons, areas and edge lengths, and batch interfaces. The roadmap asks for none of them. A million points take about two and a half minutes, 80 times as long as in H3 ([cost](PARITY.md#aggregation-example)).

From this directory, use the root admitted XSH tools and run `xsht check .`, `xsht lint .`, `xsht fmt --check .`, and `xsht test`. See `PARITY.md` for evidence and gaps.

To reproduce the dev-only reference comparison, check out H3 at the commit in `reference.lock.json` under `../../.work/tmp/h3`, verify the listed source hashes, configure and build it with CMake, then compile `reference/check.c`, `reference/geometry.c`, `reference/centers.c` and `reference/resolutions.c` against its generated include directory and static library. `reference/geometry.c` generates synthetic latitude/longitude points, evaluates them at resolution 0 and prints great-circle distance pairs; `reference/geometry.xsh` converts the same points natively. `reference/centers.c` generates the 122 resolution-0 cell IDs and checks `reference/centers.xsh` center results against H3 with lat/lng tolerances and exact roundtrip. `reference/resolutions.c` generates points and cells across resolutions 0-15 (pentagons, poles, the antimeridian and icosahedron edges included) and checks the `reference/resolutions.xsh` conversions against H3. `reference/topology.sh H3_BUILD_DIR WORK_DIR` builds and runs the hierarchy, grid, distance, coverage and boundary comparisons and compares the example with H3 (`reference/hierarchy.*`, `grid.*`, `distance.*`, `coverage.*`, `boundary.*` and `aggregate.c`). `reference/negative.sh WORK_DIR` then shows on a sample that the distance and coverage comparisons fail when the code is wrong. On Linux build H3 and these programs with `musl-gcc`, because points on a cell edge follow the last bit of [the libm](PARITY.md#the-reference-libm). See `PARITY.md` for the commands. The reference is not a production dependency.
