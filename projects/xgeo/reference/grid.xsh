use cell
use grid

pure reason(error: cell.CellError) -> Str {
  match error {
    cell.Invalid => "invalid"
    cell.ResolutionMismatch => "mismatch"
    cell.InvalidDistance => "distance"
    cell.TooManyCells => "limit"
    else => "unexpected"
  }
}

# Answers queries in the form reference/grid.c prints from H3: each ring sorted by ID.
cli main check(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let parts = line.split(" ")
    let id = parts[1] as Int
    if parts[0] == "disk" {
      match grid.grid_rings(id, parts[2] as Int) {
        Ok(found_rings) => {
          var rings = found_rings
          # Distance 1 is answered by `neighbors`, which must not list a cell twice.
          if rings.len() == 2 {
            rings[1] = grid.neighbors(id) ?? []
          }

          print $line
          for ring in rings {
            let cells = ring |> sort |> collect()
            let shown = [f"{found}" for found in cells].join(" ")
            print f"{cells.len()} {shown}"
          }
        }
        Err(error) => print f"{line} {reason(error)}"
      }
    } else {
      match grid.are_neighbors(id, parts[2] as Int) {
        Ok(answer) => print f"{line} {answer}"
        Err(error) => print f"{line} {reason(error)}"
      }
    }
  }
}
