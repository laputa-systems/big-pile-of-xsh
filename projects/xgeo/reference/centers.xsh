use cell

cli main(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let id = line as Int
    if let Ok(g) = cell.cell_to_lat_lng(id) {
      print f"{id} {g.lat} {g.lng}"
    } else {
      print f"{id} err"
    }
  }
}
