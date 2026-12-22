##! Neighbors, disks and rings on the H3 grid at resolutions 0-15.

# Modified from H3 algos.c, baseCells.c and directedEdge.c.
# Copyright 2016-2021, 2026 Uber Technologies, Inc. Apache-2.0, see LICENSE-H3 and NOTICE-H3.
use cell

## Largest distance the disk and ring functions accept. A disk of 576 holds up to 997,057 cells.
export const MAX_DISTANCE = 576

# The two base cell tables are derived from baseCellNeighbors and baseCellNeighbor60CCWRots
# in baseCells.c.

## Base cell in each of the seven directions, -1 for the deleted direction of a pentagon.
export const BASE_CELL_NEIGHBORS = [
  [0, 1, 5, 2, 4, 3, 8],
  [1, 7, 6, 9, 0, 3, 2],
  [2, 6, 10, 11, 0, 1, 5],
  [3, 13, 1, 7, 4, 12, 0],
  [4, -1, 15, 8, 3, 0, 12],
  [5, 2, 18, 10, 8, 0, 16],
  [6, 14, 11, 17, 1, 9, 2],
  [7, 21, 9, 19, 3, 13, 1],
  [8, 5, 22, 16, 4, 0, 15],
  [9, 19, 14, 20, 1, 7, 6],
  [10, 11, 24, 23, 5, 2, 18],
  [11, 17, 23, 25, 2, 6, 10],
  [12, 28, 13, 26, 4, 15, 3],
  [13, 26, 21, 29, 3, 12, 7],
  [14, -1, 17, 27, 9, 20, 6],
  [15, 22, 28, 31, 4, 8, 12],
  [16, 18, 33, 30, 8, 5, 22],
  [17, 11, 14, 6, 35, 25, 27],
  [18, 24, 30, 32, 5, 10, 16],
  [19, 34, 20, 36, 7, 21, 9],
  [20, 14, 19, 9, 40, 27, 36],
  [21, 38, 19, 34, 13, 29, 7],
  [22, 16, 41, 33, 15, 8, 31],
  [23, 24, 11, 10, 39, 37, 25],
  [24, -1, 32, 37, 10, 23, 18],
  [25, 23, 17, 11, 45, 39, 35],
  [26, 42, 29, 43, 12, 28, 13],
  [27, 40, 35, 46, 14, 20, 17],
  [28, 31, 42, 44, 12, 15, 26],
  [29, 43, 38, 47, 13, 26, 21],
  [30, 32, 48, 50, 16, 18, 33],
  [31, 41, 44, 53, 15, 22, 28],
  [32, 30, 24, 18, 52, 50, 37],
  [33, 30, 49, 48, 22, 16, 41],
  [34, 19, 38, 21, 54, 36, 51],
  [35, 46, 45, 56, 17, 27, 25],
  [36, 20, 34, 19, 55, 40, 54],
  [37, 39, 52, 57, 24, 23, 32],
  [38, -1, 34, 51, 29, 47, 21],
  [39, 37, 25, 23, 59, 57, 45],
  [40, 27, 36, 20, 60, 46, 55],
  [41, 49, 53, 61, 22, 33, 31],
  [42, 58, 43, 62, 28, 44, 26],
  [43, 62, 47, 64, 26, 42, 29],
  [44, 53, 58, 65, 28, 31, 42],
  [45, 39, 35, 25, 63, 59, 56],
  [46, 60, 56, 68, 27, 40, 35],
  [47, 38, 43, 29, 69, 51, 64],
  [48, 49, 30, 33, 67, 66, 50],
  [49, -1, 61, 66, 33, 48, 41],
  [50, 48, 32, 30, 70, 67, 52],
  [51, 69, 54, 71, 38, 47, 34],
  [52, 57, 70, 74, 32, 37, 50],
  [53, 61, 65, 75, 31, 41, 44],
  [54, 71, 55, 73, 34, 51, 36],
  [55, 40, 54, 36, 72, 60, 73],
  [56, 68, 63, 77, 35, 46, 45],
  [57, 59, 74, 78, 37, 39, 52],
  [58, -1, 62, 76, 44, 65, 42],
  [59, 63, 78, 79, 39, 45, 57],
  [60, 72, 68, 80, 40, 55, 46],
  [61, 53, 49, 41, 81, 75, 66],
  [62, 43, 58, 42, 82, 64, 76],
  [63, -1, 56, 45, 79, 59, 77],
  [64, 47, 62, 43, 84, 69, 82],
  [65, 58, 53, 44, 86, 76, 75],
  [66, 67, 81, 85, 49, 48, 61],
  [67, 66, 50, 48, 87, 85, 70],
  [68, 56, 60, 46, 90, 77, 80],
  [69, 51, 64, 47, 89, 71, 84],
  [70, 67, 52, 50, 83, 87, 74],
  [71, 89, 73, 91, 51, 69, 54],
  [72, -1, 73, 55, 80, 60, 88],
  [73, 91, 72, 88, 54, 71, 55],
  [74, 78, 83, 92, 52, 57, 70],
  [75, 65, 61, 53, 94, 86, 81],
  [76, 86, 82, 96, 58, 65, 62],
  [77, 63, 68, 56, 93, 79, 90],
  [78, 74, 59, 57, 95, 92, 79],
  [79, 78, 63, 59, 93, 95, 77],
  [80, 68, 72, 60, 99, 90, 88],
  [81, 85, 94, 101, 61, 66, 75],
  [82, 96, 84, 98, 62, 76, 64],
  [83, -1, 74, 70, 100, 87, 92],
  [84, 69, 82, 64, 97, 89, 98],
  [85, 87, 101, 102, 66, 67, 81],
  [86, 76, 75, 65, 104, 96, 94],
  [87, 83, 102, 100, 67, 70, 85],
  [88, 72, 91, 73, 99, 80, 105],
  [89, 97, 91, 103, 69, 84, 71],
  [90, 77, 80, 68, 106, 93, 99],
  [91, 73, 89, 71, 105, 88, 103],
  [92, 83, 78, 74, 108, 100, 95],
  [93, 79, 90, 77, 109, 95, 106],
  [94, 86, 81, 75, 107, 104, 101],
  [95, 92, 79, 78, 109, 108, 93],
  [96, 104, 98, 110, 76, 86, 82],
  [97, -1, 98, 84, 103, 89, 111],
  [98, 110, 97, 111, 82, 96, 84],
  [99, 80, 105, 88, 106, 90, 113],
  [100, 102, 83, 87, 108, 114, 92],
  [101, 102, 107, 112, 81, 85, 94],
  [102, 101, 87, 85, 114, 112, 100],
  [103, 91, 97, 89, 116, 105, 111],
  [104, 107, 110, 115, 86, 94, 96],
  [105, 88, 103, 91, 113, 99, 116],
  [106, 93, 99, 90, 117, 109, 113],
  [107, -1, 101, 94, 115, 104, 112],
  [108, 100, 95, 92, 118, 114, 109],
  [109, 108, 93, 95, 117, 118, 106],
  [110, 98, 104, 96, 119, 111, 115],
  [111, 97, 110, 98, 116, 103, 119],
  [112, 107, 102, 101, 120, 115, 114],
  [113, 99, 116, 105, 117, 106, 121],
  [114, 112, 100, 102, 118, 120, 108],
  [115, 110, 107, 104, 120, 119, 112],
  [116, 103, 119, 111, 113, 105, 121],
  [117, -1, 109, 118, 113, 121, 106],
  [118, 120, 108, 114, 117, 121, 109],
  [119, 111, 115, 110, 121, 116, 120],
  [120, 115, 114, 112, 121, 119, 118],
  [121, 116, 120, 119, 117, 113, 118],
]

## Counterclockwise rotations into the orientation of the base cell in each direction.
export const BASE_CELL_NEIGHBOR_ROTS = [
  [0, 5, 0, 0, 1, 5, 1],
  [0, 0, 1, 0, 1, 0, 1],
  [0, 0, 0, 0, 0, 5, 0],
  [0, 5, 0, 0, 2, 5, 1],
  [0, -1, 1, 0, 3, 4, 2],
  [0, 0, 1, 0, 1, 0, 1],
  [0, 0, 0, 3, 5, 5, 0],
  [0, 0, 0, 0, 0, 5, 0],
  [0, 5, 0, 0, 0, 5, 1],
  [0, 0, 1, 3, 0, 0, 1],
  [0, 0, 1, 3, 0, 0, 1],
  [0, 3, 3, 3, 0, 0, 0],
  [0, 5, 0, 0, 3, 5, 1],
  [0, 0, 1, 0, 1, 0, 1],
  [0, -1, 3, 0, 5, 2, 0],
  [0, 5, 0, 0, 4, 5, 1],
  [0, 0, 0, 0, 0, 5, 0],
  [0, 3, 3, 3, 3, 0, 3],
  [0, 0, 0, 3, 5, 5, 0],
  [0, 3, 3, 3, 0, 0, 0],
  [0, 3, 3, 3, 0, 3, 0],
  [0, 0, 0, 3, 5, 5, 0],
  [0, 0, 1, 0, 1, 0, 1],
  [0, 3, 3, 3, 0, 3, 0],
  [0, -1, 3, 0, 5, 2, 0],
  [0, 0, 0, 3, 0, 0, 3],
  [0, 0, 0, 0, 0, 5, 0],
  [0, 3, 0, 0, 0, 3, 3],
  [0, 0, 1, 0, 1, 0, 1],
  [0, 0, 1, 3, 0, 0, 1],
  [0, 3, 3, 3, 0, 0, 0],
  [0, 0, 0, 0, 0, 5, 0],
  [0, 3, 3, 3, 3, 0, 3],
  [0, 0, 1, 3, 0, 0, 1],
  [0, 3, 3, 3, 3, 0, 3],
  [0, 0, 3, 0, 3, 0, 3],
  [0, 0, 0, 3, 0, 0, 3],
  [0, 3, 0, 0, 0, 3, 3],
  [0, -1, 3, 0, 5, 2, 0],
  [0, 3, 0, 0, 3, 3, 0],
  [0, 3, 0, 0, 3, 3, 0],
  [0, 0, 0, 3, 5, 5, 0],
  [0, 0, 0, 3, 5, 5, 0],
  [0, 3, 3, 3, 0, 0, 0],
  [0, 0, 1, 3, 0, 0, 1],
  [0, 0, 3, 0, 0, 3, 3],
  [0, 0, 0, 3, 0, 3, 0],
  [0, 3, 3, 3, 0, 3, 0],
  [0, 3, 3, 3, 0, 3, 0],
  [0, -1, 3, 0, 5, 2, 0],
  [0, 0, 0, 3, 0, 0, 3],
  [0, 3, 0, 0, 0, 3, 3],
  [0, 0, 3, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 0, 0],
  [0, 0, 3, 0, 3, 0, 3],
  [0, 0, 3, 0, 0, 3, 3],
  [0, 3, 3, 3, 0, 0, 3],
  [0, 0, 0, 3, 0, 3, 0],
  [0, -1, 3, 0, 5, 2, 0],
  [0, 3, 3, 3, 3, 3, 0],
  [0, 3, 3, 3, 3, 3, 0],
  [0, 3, 3, 3, 3, 0, 3],
  [0, 3, 3, 3, 3, 0, 3],
  [0, -1, 3, 0, 5, 2, 0],
  [0, 0, 0, 3, 0, 0, 3],
  [0, 3, 3, 3, 0, 3, 0],
  [0, 3, 0, 0, 0, 3, 3],
  [0, 3, 0, 0, 3, 3, 0],
  [0, 3, 3, 3, 0, 0, 0],
  [0, 3, 0, 0, 3, 3, 0],
  [0, 0, 3, 0, 0, 3, 3],
  [0, 0, 0, 3, 0, 3, 0],
  [0, -1, 3, 0, 5, 2, 0],
  [0, 3, 3, 3, 0, 0, 3],
  [0, 3, 3, 3, 0, 0, 3],
  [0, 0, 0, 3, 0, 0, 3],
  [0, 3, 0, 0, 0, 3, 3],
  [0, 0, 0, 3, 0, 5, 0],
  [0, 3, 3, 3, 0, 0, 0],
  [0, 0, 1, 3, 1, 0, 1],
  [0, 0, 1, 3, 1, 0, 1],
  [0, 0, 3, 0, 3, 0, 3],
  [0, 0, 3, 0, 3, 0, 3],
  [0, -1, 3, 0, 5, 2, 0],
  [0, 0, 3, 0, 0, 3, 3],
  [0, 0, 0, 3, 0, 3, 0],
  [0, 3, 0, 0, 3, 3, 0],
  [0, 3, 3, 3, 3, 3, 0],
  [0, 0, 0, 3, 0, 5, 0],
  [0, 3, 3, 3, 3, 3, 0],
  [0, 0, 0, 0, 0, 0, 1],
  [0, 3, 3, 3, 0, 0, 0],
  [0, 0, 0, 3, 0, 5, 0],
  [0, 5, 0, 0, 5, 5, 0],
  [0, 0, 3, 0, 0, 3, 3],
  [0, 0, 0, 0, 0, 0, 1],
  [0, 0, 0, 3, 0, 3, 0],
  [0, -1, 3, 0, 5, 2, 0],
  [0, 3, 3, 3, 0, 0, 3],
  [0, 5, 0, 0, 5, 5, 0],
  [0, 0, 1, 3, 1, 0, 1],
  [0, 3, 3, 3, 0, 0, 3],
  [0, 3, 3, 3, 0, 0, 0],
  [0, 0, 1, 3, 1, 0, 1],
  [0, 3, 3, 3, 3, 3, 0],
  [0, 0, 0, 0, 0, 0, 1],
  [0, 0, 1, 0, 3, 5, 1],
  [0, -1, 3, 0, 5, 2, 0],
  [0, 5, 0, 0, 5, 5, 0],
  [0, 0, 1, 0, 4, 5, 1],
  [0, 3, 3, 3, 0, 0, 0],
  [0, 0, 0, 3, 0, 5, 0],
  [0, 0, 0, 3, 0, 5, 0],
  [0, 0, 1, 0, 2, 5, 1],
  [0, 0, 0, 0, 0, 0, 1],
  [0, 0, 1, 3, 1, 0, 1],
  [0, 5, 0, 0, 5, 5, 0],
  [0, -1, 1, 0, 3, 4, 2],
  [0, 0, 1, 0, 0, 5, 1],
  [0, 0, 0, 0, 0, 0, 1],
  [0, 5, 0, 0, 5, 5, 0],
  [0, 0, 1, 0, 1, 5, 1],
]

# A digit moved one step in a direction gives a new digit and a step to take one
# resolution coarser (0 for none). Derived from the tables of the same name in algos.c.
const NEW_DIGIT_II = [
  [0, 1, 2, 3, 4, 5, 6],
  [1, 4, 3, 6, 5, 2, 0],
  [2, 3, 1, 4, 6, 0, 5],
  [3, 6, 4, 5, 0, 1, 2],
  [4, 5, 6, 0, 2, 3, 1],
  [5, 2, 0, 1, 3, 6, 4],
  [6, 0, 5, 2, 1, 4, 3],
]

const NEW_ADJUSTMENT_II = [
  [0, 0, 0, 0, 0, 0, 0],
  [0, 1, 0, 1, 0, 5, 0],
  [0, 0, 2, 3, 0, 0, 2],
  [0, 1, 3, 3, 0, 0, 0],
  [0, 0, 0, 0, 4, 4, 6],
  [0, 5, 0, 0, 4, 5, 0],
  [0, 0, 2, 0, 6, 0, 6],
]

const NEW_DIGIT_III = [
  [0, 1, 2, 3, 4, 5, 6],
  [1, 2, 3, 4, 5, 6, 0],
  [2, 3, 4, 5, 6, 0, 1],
  [3, 4, 5, 6, 0, 1, 2],
  [4, 5, 6, 0, 1, 2, 3],
  [5, 6, 0, 1, 2, 3, 4],
  [6, 0, 1, 2, 3, 4, 5],
]

const NEW_ADJUSTMENT_III = [
  [0, 0, 0, 0, 0, 0, 0],
  [0, 1, 0, 3, 0, 1, 0],
  [0, 0, 2, 2, 0, 0, 6],
  [0, 3, 2, 3, 0, 0, 0],
  [0, 0, 0, 0, 4, 5, 4],
  [0, 1, 0, 0, 5, 5, 0],
  [0, 0, 6, 0, 4, 0, 6],
]

pure digits_of(id: Int, resolution: Int) -> List[Int] {
  [id.word_shr(3 * (15 - r)).word_and(7) for r in range(1, resolution + 1)]
}

pure with_digits(id: Int, resolution: Int, digits: List[Int]) -> Int {
  var bits = 0
  for digit in digits {
    bits = bits * 8 + digit
  }

  let unused = 3 * (15 - resolution)
  id.word_sar(45).word_shl(45) + bits.word_shl(unused) + 1.word_shl(unused) - 1
}

pure leading_digit(id: Int, resolution: Int) -> Int {
  for r in range(1, resolution + 1) {
    let digit = id.word_shr(3 * (15 - r)).word_and(7)
    return digit when digit != 0
  }

  0
}

pure rotate(id: Int, resolution: Int, clockwise: Bool) -> Int {
  with_digits(id, resolution, cell.rotate_digits(digits_of(id, resolution), clockwise))
}

# The cell next to a valid cell in a direction from 1 through 6, or 0 where a pentagon has
# no cell. H3 also returns how later steps have to turn, which only its spiral walk needs.
pure step(id: Int, resolution: Int, direction: Int) -> Int {
  let base = id.word_shr(45).word_and(127)
  var current = id
  var dir = direction
  var r = resolution
  while r > 0 and dir != 0 {
    let shift = 3 * (15 - r)
    let digit = current.word_shr(shift).word_and(7)
    if r % 2 == 1 {
      current += (NEW_DIGIT_II[digit][dir] - digit).word_shl(shift)
      dir = NEW_ADJUSTMENT_II[digit][dir]
    } else {
      current += (NEW_DIGIT_III[digit][dir] - digit).word_shl(shift)
      dir = NEW_ADJUSTMENT_III[digit][dir]
    }

    r -= 1
  }

  var next_base = base
  var rotations = 0
  if dir != 0 {
    next_base = BASE_CELL_NEIGHBORS[base][dir]
    if next_base < 0 {
      # The deleted direction borders the cell in direction 5 instead. From the pentagon
      # itself that would list the cell twice.
      return 0 when resolution == 0
      next_base = BASE_CELL_NEIGHBORS[base][5]
      rotations = BASE_CELL_NEIGHBOR_ROTS[base][5]
      current = rotate(current, resolution, false)
    } else {
      rotations = BASE_CELL_NEIGHBOR_ROTS[base][dir]
    }

    current += (next_base - base).word_shl(45)
  }

  if cell.pentagon_base(next_base) {
    if leading_digit(current, resolution) == 1 {
      # The step landed in the deleted direction. Turn out of it.
      if base != next_base {
        current = rotate(current, resolution, cell.cw_offset_face(next_base, cell.home_face(base)))
      } else {
        let leading = leading_digit(id, resolution)
        return 0 when leading == 0
        current = rotate(current, resolution, leading == 5)
      }
    }

    if rotations > 0 {
      var digits = digits_of(current, resolution)
      for _ in range(rotations) {
        digits = cell.rotate_pentagon_digits(digits, false)
      }

      current = with_digits(current, resolution, digits)
    }
  } else if rotations > 0 {
    var digits = digits_of(current, resolution)
    for _ in range(rotations) {
      digits = cell.rotate_digits(digits, false)
    }

    current = with_digits(current, resolution, digits)
  }

  current
}

pure neighbors_of(id: Int, resolution: Int) -> List[Int] {
  collect {
    for direction in [2, 3, 1, 5, 4, 6] {
      let next = step(id, resolution, direction)
      yield next when next != 0
    }
  }
}

## The six cells that share a side with a valid cell, or five around a pentagon.
export pure neighbors(id: Int) -> Result[List[Int], cell.CellError] {
  let c = cell.decode(id)?
  Ok(neighbors_of(id, c.resolution))
}

## Whether two valid cells of one resolution share a side. A cell is not its own neighbor.
export pure are_neighbors(a: Int, b: Int) -> Result[Bool, cell.CellError] {
  let first = cell.decode(a)?
  let second = cell.decode(b)?
  fail .ResolutionMismatch when first.resolution != second.resolution
  Ok(b in neighbors_of(a, first.resolution))
}

## The cells at each grid distance from 0 through `k`. `rings[d]` holds those exactly `d` steps
## away and is empty once the grid is used up. The order within a ring is not specified.
export pure grid_rings(id: Int, k: Int) -> Result[List[List[Int]], cell.CellError] {
  fail .InvalidDistance when k < 0
  let resolution = cell.decode(id)?.resolution
  fail .TooManyCells when k > MAX_DISTANCE
  var seen = [id].to_set()
  var ring = [id]
  var rings = [ring]
  for _ in range(k) {
    let next: List[Int] = collect {
      for origin in ring {
        for found in neighbors_of(origin, resolution) {
          if ! (found in seen) {
            seen = seen.add(found)
            yield found
          }
        }
      }
    }

    ring = next
    rings += [ring]
  }

  Ok(rings)
}

## Every cell within grid distance `k` of a valid cell, nearest rings first.
export pure grid_disk(id: Int, k: Int) -> Result[List[Int], cell.CellError] {
  let rings = grid_rings(id, k)?
  Ok(
    [
      found
      for ring in rings
      for found in ring
    ],
  )
}

## The cells at exactly grid distance `k` from a valid cell.
export pure grid_ring(id: Int, k: Int) -> Result[List[Int], cell.CellError] {
  Ok(grid_rings(id, k)?[k])
}
