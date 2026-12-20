##! H3 cell index encoding, decoding and resolution-0 coordinate conversion.

# Modified from H3 faceijk.c, baseCells.c, coordijk.h, constants.h and vec3d.h.
# Copyright 2016-2023, 2026 Uber Technologies, Inc. Apache-2.0, see LICENSE-H3 and NOTICE-H3.
use geo

## Invalid cell index, components, coordinate or resolution.
export enum CellError { Invalid, UnsupportedResolution, InvalidLatLng }

## Decoded resolution, base cell and active digits.
export type Cell = {resolution: Int, base: Int, digits: List[Int]}

const TWO_PI = 6.28318530717958647692528676655900576839433
const EPSILON = 0.0000000000000001
const M_RSIN60 = 1.1547005383792515290182975610039149112953
const M_SQRT3_2 = 0.8660254037844386467637231707529361834714
const INV_RES0_U_GNOMONIC = 2.61803398874989588842
const RES0_U_GNOMONIC = 0.38196601125010500003

# Icosahedron face centers and the class-II axis azimuth per face, derived from
# the pinned H3 faceijk.c. The resolution-0 base cell lookup has three nine-entry
# rows of face ijk coordinates per face, derived from baseCells.c at the commit
# in reference.lock.json.
const FACE_CENTERS = [
  [0.2199307791404606, 0.6583691780274996, 0.7198475378926182],
  [-0.2139234834501421, 0.1478171829550703, 0.9656017935214205],
  [0.1092625278784797, -0.4811951572873210, 0.8697775121287253],
  [0.7428567301586791, -0.3593941678278028, 0.5648005936517033],
  [0.8112534709140969, 0.3448953237639384, 0.4721387736413930],
  [-0.1055498149613921, 0.9794457296411413, 0.1718874610009365],
  [-0.8075407579970092, 0.1533552485898818, 0.5695261994882688],
  [-0.2846148069787907, -0.8644080972654206, 0.4144792552473539],
  [0.7405621473854482, -0.6673299564565524, -0.0789837646326737],
  [0.8512303986474293, 0.4722343788582681, -0.2289137388687808],
  [-0.7405621473854481, 0.6673299564565524, 0.0789837646326737],
  [-0.8512303986474292, -0.4722343788582682, 0.2289137388687808],
  [0.1055498149613919, -0.9794457296411413, -0.1718874610009365],
  [0.8075407579970092, -0.1533552485898819, -0.5695261994882688],
  [0.2846148069787908, 0.8644080972654204, -0.4144792552473539],
  [-0.7428567301586791, 0.3593941678278027, -0.5648005936517033],
  [-0.8112534709140971, -0.3448953237639382, -0.4721387736413930],
  [-0.2199307791404607, -0.6583691780274996, -0.7198475378926182],
  [0.2139234834501420, -0.1478171829550704, -0.9656017935214205],
  [-0.1092625278784796, 0.4811951572873210, -0.8697775121287253],
]

const FACE_AXIS_AZ = [
  5.619958268523939882,
  5.760339081714187279,
  0.780213654393430055,
  0.430469363979999913,
  6.130269123335111400,
  2.692877706530642877,
  2.982963003477243874,
  3.532912002790141181,
  3.494305004259568154,
  3.003214169499538391,
  5.930472956509811562,
  0.138378484090254847,
  0.448714947059150361,
  0.158629650112549365,
  5.891865957979238535,
  2.711123289609793325,
  3.294508837434268316,
  3.804819692245439833,
  3.664438879055192436,
  2.361378999196363184,
]

const FACE_IJK_BASE_CELLS = [
  [16, 18, 24, 33, 30, 32, 49, 48, 50],
  [8, 5, 10, 22, 16, 18, 41, 33, 30],
  [4, 0, 2, 15, 8, 5, 31, 22, 16],
  [2, 6, 14, 10, 11, 17, 24, 23, 25],
  [0, 1, 9, 5, 2, 6, 18, 10, 11],
  [4, 3, 7, 8, 0, 1, 16, 5, 2],
  [7, 21, 38, 9, 19, 34, 14, 20, 36],
  [3, 13, 29, 1, 7, 21, 6, 9, 19],
  [4, 12, 26, 0, 3, 13, 2, 1, 7],
  [26, 42, 58, 29, 43, 62, 38, 47, 64],
  [12, 28, 44, 13, 26, 42, 21, 29, 43],
  [4, 15, 31, 3, 12, 28, 7, 13, 26],
  [31, 41, 49, 44, 53, 61, 58, 65, 75],
  [15, 22, 33, 28, 31, 41, 42, 44, 53],
  [4, 8, 16, 12, 15, 22, 26, 28, 31],
  [50, 48, 49, 32, 30, 33, 24, 18, 16],
  [70, 67, 66, 52, 50, 48, 37, 32, 30],
  [83, 87, 85, 74, 70, 67, 57, 52, 50],
  [25, 23, 24, 17, 11, 10, 14, 6, 2],
  [45, 39, 37, 35, 25, 23, 27, 17, 11],
  [63, 59, 57, 56, 45, 39, 46, 35, 25],
  [36, 20, 14, 34, 19, 9, 38, 21, 7],
  [55, 40, 27, 54, 36, 20, 51, 34, 19],
  [72, 60, 46, 73, 55, 40, 71, 54, 36],
  [64, 47, 38, 62, 43, 29, 58, 42, 26],
  [84, 69, 51, 82, 64, 47, 76, 62, 43],
  [97, 89, 71, 98, 84, 69, 96, 82, 64],
  [75, 65, 58, 61, 53, 44, 49, 41, 31],
  [94, 86, 76, 81, 75, 65, 66, 61, 53],
  [107, 104, 96, 101, 94, 86, 85, 81, 75],
  [57, 59, 63, 74, 78, 79, 83, 92, 95],
  [37, 39, 45, 52, 57, 59, 70, 74, 78],
  [24, 23, 25, 32, 37, 39, 50, 52, 57],
  [46, 60, 72, 56, 68, 80, 63, 77, 90],
  [27, 40, 55, 35, 46, 60, 45, 56, 68],
  [14, 20, 36, 17, 27, 40, 25, 35, 46],
  [71, 89, 97, 73, 91, 103, 72, 88, 105],
  [51, 69, 84, 54, 71, 89, 55, 73, 91],
  [38, 47, 64, 34, 51, 69, 36, 54, 71],
  [96, 104, 107, 98, 110, 115, 97, 111, 119],
  [76, 86, 94, 82, 96, 104, 84, 98, 110],
  [58, 65, 75, 62, 76, 86, 64, 82, 96],
  [85, 87, 83, 101, 102, 100, 107, 112, 114],
  [66, 67, 70, 81, 85, 87, 94, 101, 102],
  [49, 48, 50, 61, 66, 67, 75, 81, 85],
  [95, 92, 83, 79, 78, 74, 63, 59, 57],
  [109, 108, 100, 93, 95, 92, 77, 79, 78],
  [117, 118, 114, 106, 109, 108, 90, 93, 95],
  [90, 77, 63, 80, 68, 56, 72, 60, 46],
  [106, 93, 79, 99, 90, 77, 88, 80, 68],
  [117, 109, 95, 113, 106, 93, 105, 99, 90],
  [105, 88, 72, 103, 91, 73, 97, 89, 71],
  [113, 99, 80, 116, 105, 88, 111, 103, 91],
  [117, 106, 90, 121, 113, 99, 119, 116, 105],
  [119, 111, 97, 115, 110, 98, 107, 104, 96],
  [121, 116, 103, 120, 119, 111, 112, 115, 110],
  [117, 113, 105, 118, 121, 116, 114, 120, 119],
  [114, 112, 107, 100, 102, 101, 83, 87, 85],
  [118, 120, 115, 108, 114, 112, 92, 100, 102],
  [117, 121, 119, 109, 118, 120, 95, 108, 114],
]

# Home face and ijk+ coordinates of each resolution-0 base cell, encoded as
# face * 27 + i * 9 + j * 3 + k, derived from baseCells.c at the commit in
# reference.lock.json.
const BASE_CELL_HOME = [
  36,
  66,
  27,
  63,
  18,
  39,
  28,
  54,
  9,
  57,
  30,
  31,
  90,
  93,
  315,
  117,
  0,
  165,
  1,
  58,
  190,
  55,
  12,
  163,
  288,
  162,
  81,
  306,
  120,
  84,
  4,
  108,
  138,
  3,
  192,
  309,
  189,
  279,
  342,
  172,
  199,
  109,
  82,
  85,
  111,
  171,
  297,
  217,
  136,
  396,
  135,
  333,
  282,
  112,
  336,
  198,
  300,
  270,
  369,
  271,
  298,
  246,
  219,
  180,
  216,
  244,
  387,
  145,
  436,
  226,
  144,
  324,
  207,
  327,
  273,
  243,
  360,
  433,
  409,
  408,
  435,
  390,
  363,
  153,
  225,
  378,
  253,
  379,
  460,
  325,
  432,
  463,
  406,
  442,
  252,
  405,
  351,
  234,
  354,
  469,
  516,
  381,
  517,
  462,
  352,
  459,
  441,
  261,
  415,
  414,
  490,
  487,
  514,
  468,
  513,
  489,
  496,
  531,
  522,
  486,
  523,
  495,
]

pure finite_float(value: Float) -> Bool {
  value.abs() <= 1.7976931348623157e308
}

pure pos_angle_rads(rads: Float) -> Float {
  var tmp = rads
  if rads < 0.0 {
    tmp = rads + TWO_PI
  }

  if rads >= TWO_PI {
    tmp = tmp - TWO_PI
  }

  tmp
}

pure trunc_nonneg(value: Float) -> Int {
  value.floor() ?? 0
}

pure azimuth_rads(p1x: Float, p1y: Float, p1z: Float, px: Float, py: Float, pz: Float) -> Float {
  var nx = -p1z * p1x
  var ny = -p1z * p1y
  var nz = 1.0 - p1z * p1z
  let nn = (nx * nx + ny * ny + nz * nz).sqrt()
  nx = nx / nn
  ny = ny / nn
  nz = nz / nn
  let ex = ny * p1z - nz * p1y
  let ey = nz * p1x - nx * p1z
  let ez = nx * p1y - ny * p1x
  let dot = px * p1x + py * p1y + pz * p1z
  var qx = px - dot * p1x
  var qy = py - dot * p1y
  var qz = pz - dot * p1z
  let qn = (qx * qx + qy * qy + qz * qz).sqrt()
  qx = qx / qn
  qy = qy / qn
  qz = qz / qn
  let east_dot = qx * ex + qy * ey + qz * ez
  let north_dot = qx * nx + qy * ny + qz * nz
  east_dot.atan2(north_dot)
}

pure base_cell_from_hex2d(face: Int, vx: Float, vy: Float) -> Result[Int, CellError] {
  let a1 = vx.abs()
  let a2 = vy.abs()
  let x2 = a2 * M_RSIN60
  let x1 = a1 + x2 / 2.0
  let m1 = trunc_nonneg(x1)
  let m2 = trunc_nonneg(x2)
  let r1 = x1 - m1.float()
  let r2 = x2 - m2.float()
  var i = 0
  var j = 0
  if r1 < 0.5 {
    if r1 < 1.0 / 3.0 {
      if r2 < (1.0 + r1) / 2.0 {
        i = m1
        j = m2
      } else {
        i = m1
        j = m2 + 1
      }
    } else {
      if r2 < 1.0 - r1 {
        j = m2
      } else {
        j = m2 + 1
      }

      if 1.0 - r1 <= r2 and r2 < 2.0 * r1 {
        i = m1 + 1
      } else {
        i = m1
      }
    }
  } else if r1 < 2.0 / 3.0 {
    if r2 < 1.0 - r1 {
      j = m2
    } else {
      j = m2 + 1
    }

    if 2.0 * r1 - 1.0 < r2 and r2 < 1.0 - r1 {
      i = m1
    } else {
      i = m1 + 1
    }
  } else {
    if r2 < r1 / 2.0 {
      i = m1 + 1
      j = m2
    } else {
      i = m1 + 1
      j = m2 + 1
    }
  }

  if vx < 0.0 {
    if j % 2 == 0 {
      let axisi = j / 2
      let diff = i - axisi
      i = i - 2 * diff
    } else {
      let axisi = (j + 1) / 2
      let diff = i - axisi
      i = i - (2 * diff + 1)
    }
  }

  if vy < 0.0 {
    i = i - (2 * j + 1) / 2
    j = -1 * j
  }

  var k = 0
  if i < 0 {
    j -= i
    k -= i
    i = 0
  }

  if j < 0 {
    i -= j
    k -= j
    j = 0
  }

  if k < 0 {
    i -= k
    j -= k
    k = 0
  }

  var min = i
  if j < min {
    min = j
  }

  if k < min {
    min = k
  }

  if min > 0 {
    i -= min
    j -= min
    k -= min
  }

  return Err(Invalid) when i < 0 or i > 2 or j < 0 or j > 2 or k < 0 or k > 2
  Ok(FACE_IJK_BASE_CELLS[face * 3 + i][j * 3 + k])
}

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

pure vec3_to_lat_lng(x: Float, y: Float, z: Float) -> geo.LatLng {
  geo.LatLng(lat: z.atan2((x * x + y * y).sqrt()), lng: y.atan2(x))
}

pure face_ijk_center(face: Int, i: Int, j: Int, k: Int) -> geo.LatLng {
  let di = (i - k).float()
  let dj = (j - k).float()
  let vx = di - 0.5 * dj
  let vy = dj * M_SQRT3_2
  let center = FACE_CENTERS[face]
  let r = (vx * vx + vy * vy).sqrt()
  return vec3_to_lat_lng(center[0], center[1], center[2]) when r < EPSILON

  let theta = vy.atan2(vx)
  let gr = (r * RES0_U_GNOMONIC).atan2(1.0)
  let azimuth = pos_angle_rads(FACE_AXIS_AZ[face] - theta)
  let dot = center[2]
  var nx = -dot * center[0]
  var ny = -dot * center[1]
  var nz = 1.0 - dot * center[2]
  let nn = (nx * nx + ny * ny + nz * nz).sqrt()
  nx = nx / nn
  ny = ny / nn
  nz = nz / nn
  let ex = ny * center[2] - nz * center[1]
  let ey = nz * center[0] - nx * center[2]
  let ez = nx * center[1] - ny * center[0]
  let ca = azimuth.cos()
  let sa = azimuth.sin()
  let dx = ca * nx + sa * ex
  let dy = ca * ny + sa * ey
  let dz = ca * nz + sa * ez
  let cr = gr.cos()
  let sr = gr.sin()
  var x = cr * center[0] + sr * dx
  var y = cr * center[1] + sr * dy
  var z = cr * center[2] + sr * dz
  let norm = (x * x + y * y + z * z).sqrt()
  x = x / norm
  y = y / norm
  z = z / norm
  vec3_to_lat_lng(x, y, z)
}

## Convert a valid resolution-0 H3 cell index to the coordinate at its center.
export pure cell_to_lat_lng(id: Int) -> Result[geo.LatLng, CellError] {
  let c = decode(id)?
  return Err(UnsupportedResolution) when c.resolution != 0
  let code = BASE_CELL_HOME[c.base]
  let face = code / 27
  let rem = code % 27
  let i = rem / 9
  let j = rem / 3 % 3
  let k = rem % 3
  Ok(face_ijk_center(face, i, j, k))
}

## Convert a radian coordinate to its containing resolution-0 H3 cell index.
export pure lat_lng_to_cell(g: geo.LatLng, resolution: Int) -> Result[Int, CellError] {
  return Err(UnsupportedResolution) when resolution != 0
  return Err(InvalidLatLng) when ! finite_float(g.lat) or ! finite_float(g.lng)

  let cos_lat = g.lat.cos()
  let px = g.lng.cos() * cos_lat
  let py = g.lng.sin() * cos_lat
  let pz = g.lat.sin()
  var face = 0
  var sqd = 5.0
  for candidate in range(20) {
    let center = FACE_CENTERS[candidate]
    let dx = px - center[0]
    let dy = py - center[1]
    let dz = pz - center[2]
    let distance_sq = dx * dx + dy * dy + dz * dz
    if distance_sq < sqd {
      face = candidate
      sqd = distance_sq
    }
  }

  let cos_r = 1.0 - sqd * 0.5
  var sin_r_sq = (1.0 - cos_r) * (1.0 + cos_r)
  if sin_r_sq < 0.0 {
    sin_r_sq = 0.0
  }

  let r = sin_r_sq.sqrt().atan2(cos_r)
  if r < EPSILON {
    let base = FACE_IJK_BASE_CELLS[face * 3][0]
    return encode(Cell(resolution: 0, base:, digits: []))
  }

  let center = FACE_CENTERS[face]
  let azimuth = azimuth_rads(center[0], center[1], center[2], px, py, pz)
  let theta = pos_angle_rads(FACE_AXIS_AZ[face] - pos_angle_rads(azimuth))
  let radius = r.tan() * INV_RES0_U_GNOMONIC
  let vx = radius * theta.cos()
  let vy = radius * theta.sin()
  let base = base_cell_from_hex2d(face, vx, vy)?
  encode(Cell(resolution: 0, base:, digits: []))
}
