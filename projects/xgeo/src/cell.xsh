##! H3 cell index decoding.
## Invalid cell index.
export enum CellError { Invalid }

## Decoded resolution, base cell and active digits.
export type Cell = {resolution: Int, base: Int, digits: List[Int]}

pure pow2(n: Int) -> Int {
  var value = 1
  for _ in range(n) {
    value = value * 2
  }

  value
}

## Decode a valid nonnegative H3 cell index.
export pure decode(id: Int) -> Result[Cell, CellError] {
  guard id >= 0 and id / 72057594037927936 == 8 else {
    return Err(Invalid)
  }

  let resolution = id / 4503599627370496 % 16
  let base = id / 35184372088832 % 128
  guard base < 122 else {
    return Err(Invalid)
  }

  let pentagon = base in [4, 14, 24, 38, 49, 58, 63, 72, 83, 97, 107, 117]
  var leading = true
  let digits = collect {
    for i in range(15) {
      let digit = id / pow2(3 * (14 - i)) % 8
      if i < resolution {
        guard digit < 7 else {
          return Err(Invalid)
        }

        if leading and digit != 0 {
          guard ! (pentagon and digit == 1) else {
            return Err(Invalid)
          }

          leading = false
        }

        yield digit
      } else {
        guard digit == 7 else {
          return Err(Invalid)
        }
      }
    }
  }

  Ok({resolution: resolution, base: base, digits: digits})
}
