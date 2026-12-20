use cell
use geo

cli main(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let parts = line.split(" ")
    let g = geo.LatLng(lat: geo.degs_to_rads(parts[0] as Float), lng: geo.degs_to_rads(parts[1] as Float))
    if let Ok(id) = cell.lat_lng_to_cell(g, 0) {
      print $id
    } else {
      print "err"
    }
  }
}
