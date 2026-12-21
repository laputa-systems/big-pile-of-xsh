use cell
use geo

cli main encode(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let parts = line.split(" ")
    let g = geo.LatLng(lat: geo.degs_to_rads(parts[0] as Float), lng: geo.degs_to_rads(parts[1] as Float))
    var row = line
    for resolution in range(16) {
      if let Ok(id) = cell.lat_lng_to_cell(g, resolution) {
        row = f"{row} {id}"
      } else {
        row = f"{row} err"
      }
    }

    print $row
  }
}

cli main centers(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let id = line as Int
    if let Ok(g) = cell.cell_to_lat_lng(id) {
      print f"{id} {g.lat} {g.lng}"
    } else {
      print f"{id} err"
    }
  }
}
