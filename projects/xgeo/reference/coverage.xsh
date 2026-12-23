use cell
use compact
use geo
use polygon

pure reason(error: cell.CellError) -> Str {
  match error {
    cell.Invalid => "invalid"
    cell.UnsupportedResolution => "resolution"
    cell.InvalidLatLng => "latlng"
    cell.ResolutionMismatch => "mismatch"
    cell.TooManyCells => "limit"
    cell.DuplicateCell => "duplicate"
    cell.InvalidPolygon => "polygon"
    else => "unexpected"
  }
}

pure shown(result: Result[List[Int], cell.CellError]) -> Str {
  match result {
    Ok(cells) => [f"{cells.len()}", @[f"{id}" for id in cells]].join(" ")
    Err(error) => reason(error)
  }
}

# Loops as a vertex count and that many pairs of latitude and longitude in radians.
pure read_loops(words: List[Str]) -> Result[List[List[geo.LatLng]], Error] {
  var at = 0
  Ok(
    collect {
      while at < words.len() {
        let count = words[at] as Int
        let start = at + 1
        yield [geo.LatLng(lat: words[start + 2 * i] as Float, lng: words[start + 2 * i + 1] as Float) for i in range(count)]
        at = start + 2 * count
      }
    },
  )
}

# Answers queries in the form reference/coverage.c prints from H3.
cli main check(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let words = line.split(" ")
    if words[0] == "compact" {
      print shown(compact.compact_cells([word as Int for word in words[1..]]))
    } else if words[0] == "uncompact" {
      print shown(compact.uncompact_cells([word as Int for word in words[2..]], words[1] as Int))
    } else {
      let loops = read_loops(words[3..])?
      let area = polygon.Polygon(outer: loops[0], holes: loops[1..])
      print shown(polygon.polygon_to_cells(area, words[1] as Int, words[2] as Int))
    }
  }
}
