use cell
use distance

pure reason(error: cell.CellError) -> Str {
  match error {
    cell.Invalid => "invalid"
    cell.ResolutionMismatch => "mismatch"
    cell.Undefined => "undefined"
    cell.PentagonDistortion => "pentagon"
    cell.TooManyCells => "limit"
    else => "unexpected"
  }
}

# Answers pairs in the form reference/path.c prints from H3.
cli main check(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let parts = line.split(" ")
    let start = parts[1] as Int
    let end = parts[2] as Int
    match distance.grid_distance(start, end) {
      Err(error) => print f"{line} {reason(error)}"
      Ok(steps) => {
        if parts[0] == "distance" {
          print f"{line} {steps}"
        } else {
          match distance.grid_path(start, end) {
            Ok(cells) => {
              let shown = [f"{found}" for found in cells].join(" ")
              print f"{line} {steps} {shown}"
            }
            Err(error) => print f"{line} {steps} {reason(error)}"
          }
        }
      }
    }
  }
}
