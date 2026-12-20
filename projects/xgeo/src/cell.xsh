##! H3 cell index encoding and decoding.
## Invalid cell index or components.
export enum CellError { Invalid }

## Decoded resolution, base cell and active digits.
export type Cell = {resolution: Int, base: Int, digits: List[Int]}

pure pentagon_base(base: Int) -> Bool {
  base in [4, 14, 24, 38, 49, 58, 63, 72, 83, 97, 107, 117]
}

## Encode an H3 cell, rejecting inconsistent resolutions and deleted pentagon paths.
export pure encode(c: Cell) -> Result[Int, CellError] {
  return Err(Invalid) when c.base < 0 or c.base >= 122 or c.resolution != c.digits.len() or c.resolution > 15

  var prefix = (128 + c.resolution) * 128 + c.base
  var pentagon = pentagon_base(c.base)
  for digit in c.digits {
    return Err(Invalid) when digit < 0 or digit >= 7 or (pentagon and digit == 1)
    if digit != 0 { pentagon = false }
    prefix = prefix * 8 + digit
  }

  for _ in range(15 - c.resolution) {
    prefix = prefix * 8 + 7
  }

  Ok(prefix)
}

## Decode a valid nonnegative H3 cell index.
export pure decode(id: Int) -> Result[Cell, CellError] {
  guard id >= 0 and id / 72057594037927936 == 8 else {
    return Err(Invalid)
  }

  let resolution = id / 4503599627370496 % 16
  let base = id / 35184372088832 % 128
  return Err(Invalid) when base >= 122

  var pentagon = pentagon_base(base)
  var place = 35184372088832
  let digits = collect {
    for _ in range(resolution) {
      place = place / 8
      let digit = id / place % 8
      return Err(Invalid) when digit == 7 or (pentagon and digit == 1)
      if digit != 0 { pentagon = false }
      yield digit
    }
  }

  return Err(Invalid) when id % place != place - 1
  Ok(Cell(resolution:, base:, digits:))
}
