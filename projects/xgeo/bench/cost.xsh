use cell
use distance
use geo
use grid
use polygon

# Seeded points in a box of about 11 by 14 degrees, away from pentagons.
pure point(index: Int) -> geo.LatLng {
  let lat = 40.0 + (index * 7919 % 100003).float() * 0.00011
  let lng = 5.0 + (index * 104729 % 100019).float() * 0.00014
  geo.LatLng(lat: geo.degs_to_rads(lat), lng: geo.degs_to_rads(lng))
}

pure square(half_width: Float) -> polygon.Polygon {
  let lat = 0.8
  let lng = 0.2
  polygon.Polygon(
    [
      geo.LatLng(lat: lat - half_width, lng: lng - half_width),
      geo.LatLng(lat: lat - half_width, lng: lng + half_width),
      geo.LatLng(lat: lat + half_width, lng: lng + half_width),
      geo.LatLng(lat: lat + half_width, lng: lng - half_width),
    ],
  )
}

pure measure(mode: Str, count: Int, resolution: Int) -> Result[Int, cell.CellError] {
  let start = cell.lat_lng_to_cell(point(1), resolution)?
  if mode == "cell" {
    for index in range(count) {
      let _ = cell.lat_lng_to_cell(point(index), resolution)?
    }
  } else if mode == "center" {
    for _ in range(count) {
      let _ = cell.cell_to_lat_lng(start)?
    }
  } else if mode == "disk" {
    return Ok(grid.grid_disk(start, count)?.len())
  } else if mode == "path" {
    return Ok(distance.grid_path(start, cell.lat_lng_to_cell(point(count), resolution)?)?.len())
  } else if mode == "polygon" {
    return Ok(polygon.polygon_to_cells(square(0.0001 * count.float()), resolution, polygon.MAX_CELLS)?.len())
  } else {
    for index in range(count) {
      let _ = point(index)
    }
  }

  Ok(count)
}

# Modes are cell, center, disk, path and polygon. Any other only makes the points. To count
# instructions per item, run a mode under callgrind with two counts and divide the difference
# in instructions by the difference in the items printed.
cli main cost(mode: Str, count: Int, resolution = 9) [io] {
  if let Ok(items) = measure(mode, count, resolution) {
    print f"{mode} {items}"
  } else {
    print f"{mode} failed"
  }
}
