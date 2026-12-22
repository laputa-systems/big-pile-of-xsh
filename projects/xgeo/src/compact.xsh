##! Compaction of sets of H3 cells.

# Modified from H3 h3Index.c.
# Copyright 2016-2021, 2024, 2026 Uber Technologies, Inc. Apache-2.0, see LICENSE-H3 and NOTICE-H3.
use cell
use hierarchy

## Largest list these functions take or return.
export const MAX_CELLS = 1000000

## Replace every complete set of siblings with its parent, repeatedly. The cells must be valid,
## of one resolution and distinct. The result covers the same area with the fewest cells,
## coarsest first. H3 leaves its order unspecified.
export pure compact_cells(cells: List[Int]) -> Result[List[Int], cell.CellError] {
  fail .TooManyCells when cells.len() > MAX_CELLS
  return Ok([]) when cells.is_empty()
  for id in cells {
    let _ = cell.decode(id)?
  }

  let finest = hierarchy.resolution_bits(cells[0])
  for id in cells {
    fail .ResolutionMismatch when hierarchy.resolution_bits(id) != finest
  }

  var level = cells |> sort |> collect()
  for index in range(1, level.len()) {
    fail .DuplicateCell when level[index - 1] == level[index]
  }

  var kept = []
  for step in range(finest) {
    let resolution = finest - step
    let place = hierarchy.digit_place(resolution)
    var parents = []
    var index = 0
    while index < level.len() {
      let first = level[index]
      var siblings = 1
      # Sorted siblings stand together, so a whole set runs from digit 0 to digit 6.
      if first / place % 8 == 0 {
        let parent = first - hierarchy.RESOLUTION_STEP + 7 * place
        siblings = 7
        if cell.pentagon_base(first.word_shr(45).word_and(127)) and cell.is_pentagon(parent) {
          siblings = 6
        }

        if index + siblings <= level.len() and level[index + siblings - 1] == first + 6 * place {
          parents += [parent]
        } else {
          kept += [first]
          siblings = 1
        }
      } else {
        kept += [first]
      }

      index += siblings
    }

    level = parents
    break when level.is_empty()
  }

  Ok(level + kept |> sort |> collect())
}

## Every descendant of the given cells at a finer or equal resolution, in the order given.
## Overlapping cells list their descendants more than once, as in H3.
export pure uncompact_cells(cells: List[Int], resolution: Int) -> Result[List[Int], cell.CellError] {
  var total = 0
  for id in cells {
    let _ = cell.decode(id)?
    fail .ResolutionMismatch when resolution < hierarchy.resolution_bits(id) or resolution > 15
    total += hierarchy.cell_to_children_size(id, resolution)?
    fail .TooManyCells when total > MAX_CELLS
  }

  Ok(
    collect {
      for id in cells {
        for child in hierarchy.cell_to_children(id, resolution)? {
          yield child
        }
      }
    },
  )
}
