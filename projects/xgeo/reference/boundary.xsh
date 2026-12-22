use cell

# One row per cell: the ID, then the latitude and longitude of each vertex in radians.
cli main check(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let id = line as Int
    if let Ok(vertices) = cell.cell_to_boundary(id) {
      let shown = [f"{v.lat} {v.lng}" for v in vertices].join(" ")
      print f"{id} {vertices.len()} {shown}"
    } else {
      print f"{id} invalid"
    }
  }
}
