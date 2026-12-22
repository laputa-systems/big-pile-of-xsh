##! Parents, children and child positions of H3 cells at resolutions 0-15.

# Modified from H3 h3Index.c and iterators.c.
# Copyright 2016-2021, 2026 Uber Technologies, Inc. Apache-2.0, see LICENSE-H3 and NOTICE-H3.
use cell

## Largest list `cell_to_children` returns. Seven levels below a hexagon hold 823,543 cells.
export const MAX_CHILDREN = 1000000

const MAX_RESOLUTION = 15

## One in the resolution field.
export const RESOLUTION_STEP = 4503599627370496

## The resolution field, read without validating the rest of the index, because H3
## reports a bad resolution argument before it looks at the cell.
export pure resolution_bits(id: Int) -> Int {
  id.word_shr(52).word_and(15)
}

## A one in the digit position of `resolution`. Every finer digit is below it.
export pure digit_place(resolution: Int) -> Int {
  1.word_shl(3 * (MAX_RESOLUTION - resolution))
}

pure hexagon_children(levels: Int) -> Int {
  var count = 1
  for _ in range(levels) {
    count *= 7
  }

  count
}

pure pentagon_children(levels: Int) -> Int {
  1 + 5 * (hexagon_children(levels) - 1) / 6
}

pure check_finer(id: Int, resolution: Int) -> Result[Int, cell.CellError] {
  let own = resolution_bits(id)
  fail .UnsupportedResolution when resolution < own or resolution > MAX_RESOLUTION
  Ok(resolution - own)
}

# The center child has a zero digit at every level below its parent.
pure center_child(id: Int, resolution: Int, child_resolution: Int) -> Int {
  let levels = child_resolution - resolution
  id + levels * RESOLUTION_STEP - (digit_place(resolution) - digit_place(child_resolution))
}

## The cell at a coarser or equal resolution that holds this cell in the hierarchy.
export pure cell_to_parent(id: Int, resolution: Int) -> Result[Int, cell.CellError] {
  let own = resolution_bits(id)
  fail .UnsupportedResolution when resolution < 0 or resolution > MAX_RESOLUTION
  fail .ResolutionMismatch when resolution > own
  let _ = cell.decode(id)?
  Ok((id - (own - resolution) * RESOLUTION_STEP).word_or(digit_place(resolution) - 1))
}

## The exact number of descendants at a finer or equal resolution.
export pure cell_to_children_size(id: Int, resolution: Int) -> Result[Int, cell.CellError] {
  let levels = check_finer(id, resolution)?
  return Ok(pentagon_children(levels)) when cell.is_pentagon(id)
  Ok(hexagon_children(levels))
}

## The descendant at a finer or equal resolution that shares this cell's center.
export pure cell_to_center_child(id: Int, resolution: Int) -> Result[Int, cell.CellError] {
  let _ = check_finer(id, resolution)?
  let _ = cell.decode(id)?
  Ok(center_child(id, resolution_bits(id), resolution))
}

## Every descendant at a finer or equal resolution in H3 order, at most `MAX_CHILDREN` of them.
export pure cell_to_children(id: Int, resolution: Int) -> Result[List[Int], cell.CellError] {
  fail .TooManyCells when cell_to_children_size(id, resolution)? > MAX_CHILDREN
  let own = resolution_bits(id)
  let pentagon = cell.is_pentagon(id)?
  var cells = [center_child(id, own, resolution)]
  for finer in range(own + 1, resolution + 1) {
    let place = digit_place(finer)
    # Only the first cell can be a pentagon. It has no child in direction 1.
    var skip = pentagon
    cells = collect {
      for parent in cells {
        for digit in range(7) {
          yield parent + digit * place unless skip and digit == 1
        }

        skip = false
      }
    }
  }

  Ok(cells)
}

## This cell's position in `cell_to_children` of its parent at a coarser or equal resolution.
export pure cell_to_child_pos(id: Int, parent_resolution: Int) -> Result[Int, cell.CellError] {
  var pentagon = cell.is_pentagon(cell_to_parent(id, parent_resolution)?)?
  let own = resolution_bits(id)
  var position = 0
  for resolution in range(parent_resolution + 1, own + 1) {
    let digit = id.word_shr(3 * (MAX_RESOLUTION - resolution)).word_and(7)
    if digit != 0 {
      let levels = own - resolution
      if pentagon {
        position += pentagon_children(levels) + (digit - 2) * hexagon_children(levels)
        pentagon = false
      } else {
        position += digit * hexagon_children(levels)
      }
    }
  }

  Ok(position)
}

## The child at a position of `cell_to_children`, computed without listing the children.
export pure child_pos_to_cell(position: Int, parent: Int, resolution: Int) -> Result[Int, cell.CellError] {
  let own = resolution_bits(parent)
  fail .UnsupportedResolution when resolution < 0 or resolution > MAX_RESOLUTION
  fail .ResolutionMismatch when resolution < own
  let size = cell_to_children_size(parent, resolution)?
  fail .InvalidPosition when position < 0 or position >= size
  var pentagon = cell.is_pentagon(parent)?
  var child = center_child(parent, own, resolution)
  var rest = position
  for finer in range(own + 1, resolution + 1) {
    let width = hexagon_children(resolution - finer)
    var digit = 0
    if ! pentagon {
      digit = rest / width
      rest = rest % width
    } else if rest >= pentagon_children(resolution - finer) {
      rest -= pentagon_children(resolution - finer)
      digit = rest / width + 2
      rest = rest % width
      pentagon = false
    }

    child += digit * digit_place(finer)
  }

  Ok(child)
}
