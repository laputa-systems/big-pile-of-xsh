use cell
use hierarchy

pure reason(error: cell.CellError) -> Str {
  match error {
    cell.Invalid => "invalid"
    cell.UnsupportedResolution => "resolution"
    cell.ResolutionMismatch => "mismatch"
    cell.InvalidPosition => "position"
    cell.InvalidDistance => "distance"
    cell.TooManyCells => "limit"
    cell.InvalidLatLng => "latlng"
  }
}

pure shown(result: Result[Int, cell.CellError]) -> Str {
  match result {
    Ok(value) => f"{value}"
    Err(error) => reason(error)
  }
}

# One row per query, in the form reference/hierarchy.c prints from H3.
cli main check(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let parts = line.split(" ")
    let id = parts[1] as Int
    if parts[0] == "levels" {
      var row = f"{id}"
      for resolution in range(-1, 17) {
        let parent = shown(hierarchy.cell_to_parent(id, resolution))
        let size = shown(hierarchy.cell_to_children_size(id, resolution))
        let center = shown(hierarchy.cell_to_center_child(id, resolution))
        let position = shown(hierarchy.cell_to_child_pos(id, resolution))
        row = f"{row} {parent} {size} {center} {position}"
      }

      print $row
    } else if parts[0] == "children" {
      let resolution = parts[2] as Int
      match hierarchy.cell_to_children(id, resolution) {
        Ok(cells) => {
          print f"{id} {resolution} {cells.len()}"
          for child in cells {
            print $child
          }
        }
        Err(error) => print f"{id} {resolution} {reason(error)}"
      }
    } else {
      print f"{line} {shown(hierarchy.child_pos_to_cell(parts[3] as Int, id, parts[2] as Int))}"
    }
  }
}
