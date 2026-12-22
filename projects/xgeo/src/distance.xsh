##! Distances and paths between cells on the H3 grid at resolutions 0-15.

# Modified from H3 localij.c and coordijk.h.
# Copyright 2018-2020, 2026 Uber Technologies, Inc. Apache-2.0, see LICENSE-H3 and NOTICE-H3.
use cell
use grid

## Largest number of cells a path may hold.
export const MAX_PATH_CELLS = 1000000

# Clockwise turns that unfold a pentagon, by the leading digit on one side and the direction
# or leading digit on the other, -1 for the deleted direction. The reverse tables hold the
# counterclockwise turns for the way back. Derived from the tables of the same name in
# localij.c.
const PENTAGON_ROTATIONS = [
  [0, -1, 0, 0, 0, 0, 0],
  [-1, -1, -1, -1, -1, -1, -1],
  [0, -1, 0, 0, 0, 1, 0],
  [0, -1, 0, 0, 1, 1, 0],
  [0, -1, 0, 5, 0, 0, 0],
  [0, -1, 5, 5, 0, 0, 0],
  [0, -1, 0, 0, 0, 0, 0],
]

const PENTAGON_ROTATIONS_REVERSE = [
  [0, 0, 0, 0, 0, 0, 0],
  [-1, -1, -1, -1, -1, -1, -1],
  [0, 1, 0, 0, 0, 0, 0],
  [0, 1, 0, 0, 0, 1, 0],
  [0, 5, 0, 0, 0, 0, 0],
  [0, 5, 0, 5, 0, 0, 0],
  [0, 0, 0, 0, 0, 0, 0],
]

const PENTAGON_ROTATIONS_REVERSE_NONPOLAR = [
  [0, 0, 0, 0, 0, 0, 0],
  [-1, -1, -1, -1, -1, -1, -1],
  [0, 1, 0, 0, 0, 0, 0],
  [0, 1, 0, 0, 0, 1, 0],
  [0, 5, 0, 0, 0, 0, 0],
  [0, 1, 0, 5, 1, 1, 0],
  [0, 0, 0, 0, 0, 0, 0],
]

const PENTAGON_ROTATIONS_REVERSE_POLAR = [
  [0, 0, 0, 0, 0, 0, 0],
  [-1, -1, -1, -1, -1, -1, -1],
  [0, 1, 1, 1, 1, 1, 1],
  [0, 1, 0, 0, 0, 1, 0],
  [0, 1, 0, 0, 1, 1, 1],
  [0, 1, 0, 5, 1, 1, 0],
  [0, 1, 1, 0, 1, 1, 1],
]

# Leading digits between which H3 does not unfold a pentagon. Derived from FAILED_DIRECTIONS
# in localij.c.
const UNSUPPORTED_UNFOLDING = [
  [false, false, false, false, false, false, false],
  [false, false, false, false, false, false, false],
  [false, false, false, false, true, true, false],
  [false, false, false, false, true, false, true],
  [false, false, true, true, false, false, false],
  [false, false, true, false, false, false, true],
  [false, false, false, true, false, true, false],
]

const ORIGIN = cell.Ijk(i: 0, j: 0, k: 0)

type Cube = {i: Int, j: Int, k: Int}

pure turned(digits: List[Int], turns: Int, clockwise: Bool) -> List[Int] {
  var result = digits
  for _ in range(turns) {
    result = cell.rotate_digits(result, clockwise)
  }

  result
}

pure turned_on_pentagon(digits: List[Int], turns: Int, clockwise: Bool) -> List[Int] {
  var result = digits
  for _ in range(turns) {
    result = cell.rotate_pentagon_digits(result, clockwise)
  }

  result
}

pure turned_clockwise(address: cell.Ijk, turns: Int) -> cell.Ijk {
  var result = address
  for _ in range(turns) {
    result = cell.ijk_rotate_cw(result)
  }

  result
}

pure base_direction(from: Int, to: Int) -> Int {
  for direction in range(7) {
    return direction when grid.BASE_CELL_NEIGHBORS[from][direction] == to
  }

  -1
}

# The address of a cell on the grid laid out from the origin's base cell. H3 defines it on
# the origin's base cell and its neighbors, except where a pentagon lies in the way.
pure local_address(origin: cell.Cell, target: cell.Cell) -> Result[cell.Ijk, cell.CellError] {
  let origin_pentagon = cell.pentagon_base(origin.base)
  if origin.base == target.base {
    let address = cell.descend(ORIGIN, target.digits)
    return Ok(address) when ! origin_pentagon
    let from = cell.leading_digit(origin.digits)
    let to = cell.leading_digit(target.digits)
    fail .Undefined when UNSUPPORTED_UNFOLDING[from][to]
    return Ok(turned_clockwise(address, PENTAGON_ROTATIONS[from][to]))
  }

  let direction = base_direction(origin.base, target.base)
  fail .Undefined when direction < 0
  let back = base_direction(target.base, origin.base)
  let turns = grid.BASE_CELL_NEIGHBOR_ROTS[origin.base][direction]
  var digits = target.digits
  var target_turns = 0
  var offset_turns = 0
  if cell.pentagon_base(target.base) {
    digits = turned_on_pentagon(digits, turns, true)
    let turned_back = turned_on_pentagon([back], turns, true)[0]
    let leading = cell.leading_digit(digits)
    fail .Undefined when UNSUPPORTED_UNFOLDING[leading][turned_back]
    target_turns = PENTAGON_ROTATIONS[turned_back][leading]
  } else {
    digits = turned(digits, turns, true)
    if origin_pentagon {
      let leading = cell.leading_digit(origin.digits)
      fail .Undefined when UNSUPPORTED_UNFOLDING[leading][direction]
      target_turns = PENTAGON_ROTATIONS[leading][direction]
      offset_turns = target_turns
    }
  }

  # H3 reports E_CELL_INVALID for the deleted direction, which no valid cell reaches.
  fail .Invalid when target_turns < 0
  let address = turned_clockwise(cell.descend(ORIGIN, digits), target_turns)
  let center = cell.descend(cell.ijk_neighbor(ORIGIN, direction), [0 for _ in digits])
  let offset = turned_clockwise(center, offset_turns)
  Ok(cell.ijk_normalize(address.i + offset.i, address.j + offset.j, address.k + offset.k))
}

# The cell at an address on the grid laid out from the origin's base cell.
pure cell_at_address(origin: cell.Cell, address: cell.Ijk) -> Result[Int, cell.CellError] {
  let resolution = origin.resolution
  let ascent = cell.ascend(address, resolution)
  var digits = ascent.digits
  var direction = cell.unit_ijk_to_digit(ascent.base)
  fail .Undefined when direction == 7
  let origin_pentagon = cell.pentagon_base(origin.base)
  let from = cell.leading_digit(origin.digits)
  if resolution == 0 {
    let base = grid.BASE_CELL_NEIGHBORS[origin.base][direction]
    fail .Undefined when base < 0
    return cell.encode(cell.Cell(resolution:, base:, digits:))
  }

  var turns = 0
  if direction != 0 and origin_pentagon {
    turns = PENTAGON_ROTATIONS_REVERSE[from][direction]
    direction = turned([direction], turns, false)[0]
    fail .PentagonDistortion when direction == 1
  }

  let base = grid.BASE_CELL_NEIGHBORS[origin.base][direction]
  let pentagon = cell.pentagon_base(base)
  let base_turns = grid.BASE_CELL_NEIGHBOR_ROTS[origin.base][direction]
  if direction == 0 {
    if origin_pentagon {
      turns = PENTAGON_ROTATIONS_REVERSE[from][cell.leading_digit(digits)]
      digits = turned(digits, turns, false)
    }
  } else if pentagon {
    digits = turned(digits, base_turns, false)
    let back = base_direction(base, origin.base)
    let leading = cell.leading_digit(digits)
    turns = PENTAGON_ROTATIONS_REVERSE_NONPOLAR[back][leading]
    if base == 4 or base == 117 {
      turns = PENTAGON_ROTATIONS_REVERSE_POLAR[back][leading]
    }

    digits = turned_on_pentagon(digits, turns, false)
  } else {
    digits = turned(digits, (turns + base_turns) % 6, false)
  }

  fail .PentagonDistortion when pentagon and cell.leading_digit(digits) == 1
  cell.encode(cell.Cell(resolution:, base:, digits:))
}

pure steps_between(start: cell.Cell, end: cell.Cell) -> Result[Int, cell.CellError] {
  fail .ResolutionMismatch when start.resolution != end.resolution
  let from = local_address(start, start)?
  let to = local_address(start, end)?
  let apart = cell.ijk_normalize(from.i - to.i, from.j - to.j, from.k - to.k)
  Ok(([apart.i, apart.j, apart.k] |> max) ?? 0)
}

pure cube(address: cell.Ijk) -> Cube {
  let i = address.k - address.i
  let j = address.j - address.k
  Cube(i:, j:, k: -i - j)
}

# The cells on a straight line in the address space of `start`.
pure line(start: cell.Cell, end: cell.Cell, distance: Int) -> Result[List[Int], cell.CellError] {
  let from = cube(local_address(start, start)?)
  let to = cube(local_address(start, end)?)
  let scale = 1.0 / distance.float()
  let di = (to.i - from.i).float() * scale
  let dj = (to.j - from.j).float() * scale
  let dk = (to.k - from.k).float() * scale
  Ok(
    collect {
      for n in range(distance + 1) {
        let i = from.i.float() + di * n.float()
        let j = from.j.float() + dj * n.float()
        let k = from.k.float() + dk * n.float()
        var ri = i.round() ?? 0
        var rj = j.round() ?? 0
        let rk = k.round() ?? 0
        let i_off = (ri.float() - i).abs()
        let j_off = (rj.float() - j).abs()
        let k_off = (rk.float() - k).abs()
        # Keep the sum zero by giving up the coordinate that was rounded the most.
        if i_off > j_off and i_off > k_off {
          ri = -rj - rk
        } else if j_off > k_off {
          rj = -ri - rk
        }

        yield cell_at_address(start, cell.ijk_normalize(-ri, rj, 0))?
      }
    },
  )
}

## The number of steps between two valid cells of one resolution. H3 defines it only between
## cells whose base cells are equal or adjacent, and not for every pair near a pentagon.
## Everything else is `Undefined`.
export pure grid_distance(start: Int, end: Int) -> Result[Int, cell.CellError] {
  steps_between(cell.decode(start)?, cell.decode(end)?)
}

## The cells on a line between two valid cells, both included, where `grid_distance` is
## defined. `PentagonDistortion` and `Undefined` mark lines that run through a pentagon's gap.
export pure grid_path(start: Int, end: Int) -> Result[List[Int], cell.CellError] {
  let first = cell.decode(start)?
  let last = cell.decode(end)?
  let distance = steps_between(first, last)?
  fail .TooManyCells when distance >= MAX_PATH_CELLS
  return Ok([start]) when distance == 0
  match line(first, last, distance) {
    Ok(cells) => Ok(cells)
    Err(error) => {
      # A line that cannot be laid out from one end sometimes can from the other.
      if let Ok(cells) = line(last, first, distance) {
        return Ok([cells[distance - n] for n in range(distance + 1)])
      }

      Err(error)
    }
  }
}
