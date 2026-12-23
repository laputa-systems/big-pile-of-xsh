##! Count points per H3 cell and roll the counts up to a coarser resolution.

use cell
use geo
use hierarchy

pure read_point(line: Str) -> Result[geo.LatLng, Error] {
  let words = line.split(" ")
  return Err(error.failure("expected a latitude and a longitude in degrees")) when words.len() != 2
  Ok(geo.LatLng(lat: geo.degs_to_rads(words[0] as Float), lng: geo.degs_to_rads(words[1] as Float)))
}

pure count_cells(points: List[geo.LatLng], resolution: Int) -> Result[Map[Int, Int], cell.CellError] {
  var counts: Map[Int, Int] = {}
  for point in points {
    let id = cell.lat_lng_to_cell(point, resolution)?
    counts[id] = (counts.get(id) ?? 0) + 1
  }

  Ok(counts)
}

pure roll_up(counts: Map[Int, Int], resolution: Int) -> Result[Map[Int, Int], cell.CellError] {
  var totals: Map[Int, Int] = {}
  for id in counts.keys() {
    let parent = hierarchy.cell_to_parent(id, resolution)?
    totals[parent] = (totals.get(parent) ?? 0) + counts[id]
  }

  Ok(totals)
}

pure rows(counts: Map[Int, Int], resolution: Int) -> List[Str] {
  [f"{resolution} {id} {counts[id]}" for id in counts.keys() |> sort]
}

# Reads one point per line, latitude and longitude in degrees. Prints one row per occupied
# cell, first at `resolution` and then at the coarser `parent`: resolution, cell and points.
cli main count(input: Path, resolution: Int, parent: Int) [fs, error] {
  let points = [read_point(line)? for line in input.read_lines()?]
  if let Ok(counts) = count_cells(points, resolution) {
    if let Ok(totals) = roll_up(counts, parent) {
      for row in rows(counts, resolution) + rows(totals, parent) {
        print $row
      }
    } else {
      fail f"resolution {resolution} has no parent at {parent}"
    }
  } else {
    fail f"no resolution {resolution} or a point that is no coordinate"
  }
}
