##! H3 cell index encoding, decoding and conversion between coordinates and cells at resolutions 0-15.

# Modified from H3 faceijk.c, vec2d.c, baseCells.c, coordijk.h, constants.h and vec3d.h.
# Copyright 2016-2023, 2026 Uber Technologies, Inc. Apache-2.0, see LICENSE-H3 and NOTICE-H3.
use geo

## Why a cell, coordinate or grid operation was refused. `Undefined` and `PentagonDistortion` mark
## valid cells between which H3 defines no distance or path.
export enum CellError {
    Invalid,
    UnsupportedResolution,
    InvalidLatLng,
    ResolutionMismatch,
    InvalidPosition,
    InvalidDistance,
    TooManyCells,
    Undefined,
    PentagonDistortion,
    DuplicateCell,
    InvalidPolygon,
    TooMuchWork,
}

## Decoded resolution, base cell and active digits.
export type Cell = {resolution: Int, base: Int, digits: List[Int]}

const TWO_PI = 6.28318530717958647692528676655900576839433
const EPSILON = 0.0000000000000001
const M_RSIN60 = 1.1547005383792515290182975610039149112953
const M_SQRT3_2 = 0.8660254037844386467637231707529361834714
const INV_RES0_U_GNOMONIC = 2.61803398874989588842
const RES0_U_GNOMONIC = 0.38196601125010500003
const M_SQRT7 = 2.6457513110645905905016157536392604257102
const M_RSQRT7 = 0.37796447300922722721451653623418006081576
const M_AP7_ROT_RADS = 0.333473172251832115336090755351601070065900389
const M_ONETHIRD = 0.333333333333333333333333333333333333333
const FLT_EPSILON = 0.00000011920928955078125
const MAX_RESOLUTION = 15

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

# Counterclockwise rotation count into the base cell's orientation, one entry per
# FACE_IJK_BASE_CELLS entry, derived from the same faceIjkBaseCells table.
const FACE_IJK_BASE_CELL_ROTS = [
  [0, 0, 0, 0, 0, 3, 1, 3, 3],
  [0, 5, 5, 0, 0, 0, 1, 0, 0],
  [0, 5, 5, 1, 0, 5, 1, 0, 0],
  [0, 0, 0, 0, 0, 3, 1, 3, 3],
  [0, 5, 5, 0, 0, 0, 1, 0, 0],
  [1, 5, 5, 1, 0, 5, 1, 0, 0],
  [0, 0, 0, 0, 0, 3, 1, 3, 3],
  [0, 5, 5, 0, 0, 0, 1, 0, 0],
  [2, 5, 5, 1, 0, 5, 1, 0, 0],
  [0, 0, 0, 0, 0, 3, 1, 3, 3],
  [0, 5, 5, 0, 0, 0, 1, 0, 0],
  [3, 5, 5, 1, 0, 5, 1, 0, 0],
  [0, 0, 0, 0, 0, 3, 1, 3, 3],
  [0, 5, 5, 0, 0, 0, 1, 0, 0],
  [4, 5, 5, 1, 0, 5, 1, 0, 0],
  [0, 0, 3, 0, 3, 3, 3, 3, 3],
  [0, 0, 3, 3, 0, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 0, 1, 3, 0],
  [0, 0, 3, 0, 3, 3, 3, 3, 3],
  [0, 0, 3, 3, 0, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 0, 3, 3, 0],
  [0, 0, 3, 0, 3, 3, 3, 3, 3],
  [0, 0, 3, 3, 0, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 0, 3, 3, 0],
  [0, 0, 3, 0, 3, 3, 3, 3, 3],
  [0, 0, 3, 3, 0, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 0, 3, 3, 0],
  [0, 0, 3, 0, 3, 3, 3, 3, 3],
  [0, 0, 3, 3, 0, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 0, 3, 3, 0],
  [0, 0, 3, 0, 3, 3, 3, 3, 3],
  [0, 3, 3, 0, 0, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 3, 3, 0, 0],
  [0, 0, 3, 0, 3, 3, 3, 3, 3],
  [0, 3, 3, 0, 0, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 3, 3, 0, 0],
  [0, 0, 3, 0, 3, 3, 3, 3, 3],
  [0, 3, 3, 0, 0, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 3, 3, 0, 0],
  [0, 0, 3, 0, 3, 3, 3, 3, 3],
  [0, 3, 3, 0, 0, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 3, 3, 0, 0],
  [0, 0, 3, 0, 3, 3, 3, 3, 3],
  [0, 3, 3, 0, 0, 0, 3, 0, 3],
  [0, 3, 3, 3, 0, 3, 3, 0, 0],
  [0, 0, 0, 0, 0, 3, 1, 3, 3],
  [0, 0, 5, 1, 0, 0, 1, 0, 0],
  [4, 5, 5, 1, 0, 0, 1, 1, 0],
  [0, 0, 0, 0, 0, 3, 1, 3, 3],
  [0, 0, 5, 1, 0, 0, 1, 0, 0],
  [3, 5, 5, 1, 0, 0, 1, 1, 0],
  [0, 0, 0, 0, 0, 3, 1, 3, 3],
  [0, 0, 5, 1, 0, 0, 1, 0, 0],
  [2, 5, 5, 1, 0, 0, 1, 1, 0],
  [0, 0, 0, 0, 0, 3, 1, 3, 3],
  [0, 0, 5, 1, 0, 0, 1, 0, 0],
  [1, 5, 5, 1, 0, 0, 1, 1, 0],
  [0, 0, 0, 0, 0, 3, 1, 3, 3],
  [0, 0, 5, 1, 0, 0, 1, 0, 0],
  [0, 5, 5, 1, 0, 0, 1, 1, 0],
]

# Neighbor face, translation (i, j, k) in units of the resolution-0 face width
# and counterclockwise rotations for the ij, ki and jk quadrants of each face,
# derived from the pinned H3 faceNeighbors table.
const FACE_NEIGHBORS = [
  [4, 2, 0, 2, 1],
  [1, 2, 2, 0, 5],
  [5, 0, 2, 2, 3],
  [0, 2, 0, 2, 1],
  [2, 2, 2, 0, 5],
  [6, 0, 2, 2, 3],
  [1, 2, 0, 2, 1],
  [3, 2, 2, 0, 5],
  [7, 0, 2, 2, 3],
  [2, 2, 0, 2, 1],
  [4, 2, 2, 0, 5],
  [8, 0, 2, 2, 3],
  [3, 2, 0, 2, 1],
  [0, 2, 2, 0, 5],
  [9, 0, 2, 2, 3],
  [10, 2, 2, 0, 3],
  [14, 2, 0, 2, 3],
  [0, 0, 2, 2, 3],
  [11, 2, 2, 0, 3],
  [10, 2, 0, 2, 3],
  [1, 0, 2, 2, 3],
  [12, 2, 2, 0, 3],
  [11, 2, 0, 2, 3],
  [2, 0, 2, 2, 3],
  [13, 2, 2, 0, 3],
  [12, 2, 0, 2, 3],
  [3, 0, 2, 2, 3],
  [14, 2, 2, 0, 3],
  [13, 2, 0, 2, 3],
  [4, 0, 2, 2, 3],
  [5, 2, 2, 0, 3],
  [6, 2, 0, 2, 3],
  [15, 0, 2, 2, 3],
  [6, 2, 2, 0, 3],
  [7, 2, 0, 2, 3],
  [16, 0, 2, 2, 3],
  [7, 2, 2, 0, 3],
  [8, 2, 0, 2, 3],
  [17, 0, 2, 2, 3],
  [8, 2, 2, 0, 3],
  [9, 2, 0, 2, 3],
  [18, 0, 2, 2, 3],
  [9, 2, 2, 0, 3],
  [5, 2, 0, 2, 3],
  [19, 0, 2, 2, 3],
  [16, 2, 0, 2, 1],
  [19, 2, 2, 0, 5],
  [10, 0, 2, 2, 3],
  [17, 2, 0, 2, 1],
  [15, 2, 2, 0, 5],
  [11, 0, 2, 2, 3],
  [18, 2, 0, 2, 1],
  [16, 2, 2, 0, 5],
  [12, 0, 2, 2, 3],
  [19, 2, 0, 2, 1],
  [17, 2, 2, 0, 5],
  [13, 0, 2, 2, 3],
  [15, 2, 0, 2, 1],
  [18, 2, 2, 0, 5],
  [14, 0, 2, 2, 3],
]

# The twelve pentagons among the base cells.
const PENTAGON_BASES = [4, 14, 24, 38, 49, 58, 63, 72, 83, 97, 107, 117]

# Pentagon base cell and its two clockwise-offset faces, derived from
# baseCellData cwOffsetPent. The polar pentagons 4 and 117 have none.
const PENTAGON_CW_OFFSETS = [
  [14, 2, 6],
  [24, 1, 5],
  [38, 3, 7],
  [49, 0, 9],
  [58, 4, 8],
  [63, 11, 15],
  [72, 12, 16],
  [83, 10, 19],
  [97, 13, 17],
  [107, 14, 18],
]

const DIGIT_ROTATE_CCW = [0, 5, 3, 1, 6, 4, 2]
const DIGIT_ROTATE_CW = [0, 3, 6, 2, 5, 1, 4]

# Cell vertices around an origin-centered cell, counterclockwise from the i axis,
# on the aperture 3 substrate grid that holds them. Pentagons use the first five.
# Derived from vertsCII and vertsCIII in faceijk.c.
const VERTICES_CLASS_II = [[2, 1, 0], [1, 2, 0], [0, 2, 1], [0, 1, 2], [1, 0, 2], [2, 0, 1]]
const VERTICES_CLASS_III = [[5, 4, 0], [1, 5, 0], [0, 5, 4], [0, 1, 5], [4, 0, 5], [5, 0, 1]]

## Hexagon grid coordinates on three axes 120 degrees apart, nonnegative once normalized.
export type Ijk = {i: Int, j: Int, k: Int}

## Digits from an address up to its base cell, and the base cell's own address.
export type Ascent = {digits: List[Int], base: Ijk}

# Each digit's step on the i and j axes when k is taken off both, and the digit for a step at
# 3 * i + j + 4. Two axes need no normalizing between resolutions.
const DIGIT_I = [0, -1, 0, -1, 1, 0, 1]
const DIGIT_J = [0, -1, 1, 0, 0, -1, 1]
const STEP_DIGITS = [1, 3, 7, 5, 0, 2, 7, 4, 6]

type FaceIjk = {face: Int, c: Ijk}

type Vec3 = {x: Float, y: Float, z: Float}

type Basis = {north: Vec3, east: Vec3}

type Vec2 = {x: Float, y: Float}

# `over` says the address moved to the interior of another face, `edge` that it lies on
# a face edge. H3 calls these NEW_FACE and FACE_EDGE.
type Overage = {fijk: FaceIjk, over: Bool, edge: Bool}

type FaceIjkDistance = {face: Int, sqd: Float}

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

## The equal address whose smallest coordinate is zero.
export pure ijk_normalize(i0: Int, j0: Int, k0: Int) -> Ijk {
  var i = i0
  var j = j0
  var k = k0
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

  Ijk(i:, j:, k:)
}

pure ijk_rotate_ccw(c: Ijk) -> Ijk {
  ijk_normalize(c.i + c.k, c.i + c.j, c.j + c.k)
}

## Rotate an address 60 degrees clockwise about the origin.
export pure ijk_rotate_cw(c: Ijk) -> Ijk {
  ijk_normalize(c.i + c.j, c.j + c.k, c.i + c.k)
}

pure down_ap7r(c: Ijk) -> Ijk {
  ijk_normalize(3 * c.i + c.k, c.i + 3 * c.j, c.j + 3 * c.k)
}

pure down_ap3(c: Ijk) -> Ijk {
  ijk_normalize(2 * c.i + c.j, 2 * c.j + c.k, c.i + 2 * c.k)
}

pure down_ap3r(c: Ijk) -> Ijk {
  ijk_normalize(2 * c.i + c.k, c.i + 2 * c.j, c.j + 2 * c.k)
}

# H3 divides by seven in floating point and rounds half away from zero. A
# multiple of one seventh is never within 1/14 of a half, so integer rounding
# gives the same result.
pure round_div7(n: Int) -> Int {
  return (2 * n + 7) / 14 when n >= 0
  -((7 - 2 * n) / 14)
}

pure up_ap7r(c: Ijk) -> Ijk {
  let i = c.i - c.k
  let j = c.j - c.k
  ijk_normalize(round_div7(2 * i + j), round_div7(3 * j - i), 0)
}

## The address one step away in a direction from 1 through 6.
export pure ijk_neighbor(c: Ijk, digit: Int) -> Ijk {
  return c when digit <= 0 or digit >= 7
  ijk_normalize(c.i + digit / 4, c.j + digit / 2 % 2, c.k + digit % 2)
}

## The direction of a unit address, or 7 when it is farther than one step.
export pure unit_ijk_to_digit(c: Ijk) -> Int {
  return 7 when c.i > 1 or c.j > 1 or c.k > 1
  c.i * 4 + c.j * 2 + c.k
}

## Follow digits down from a base cell address, one resolution for each digit.
export pure descend(start: Ijk, digits: List[Int]) -> Ijk {
  var i = start.i - start.k
  var j = start.j - start.k
  var class_iii = true
  for digit in digits {
    let last = i
    if class_iii {
      i = 2 * i + j + DIGIT_I[digit]
      j = 3 * j - last + DIGIT_J[digit]
    } else {
      i = 3 * i - j + DIGIT_I[digit]
      j = last + 2 * j + DIGIT_J[digit]
    }

    class_iii = ! class_iii
  }

  ijk_normalize(i, j, 0)
}

## Find the digits that lead from a base cell address down to an address at a resolution.
export pure ascend(start: Ijk, resolution: Int) -> Ascent {
  var i = start.i - start.k
  var j = start.j - start.k
  var digits = [0 for _ in range(resolution)]
  for step in range(resolution) {
    let r = resolution - 1 - step
    # The step from the center of the coarser cell gives the digit.
    var di = i
    var dj = j
    if r % 2 == 0 {
      let coarse_i = round_div7(3 * i - j)
      j = round_div7(i + 2 * j)
      i = coarse_i
      di -= 2 * i + j
      dj -= 3 * j - i
    } else {
      let coarse_i = round_div7(2 * i + j)
      j = round_div7(3 * j - i)
      i = coarse_i
      di -= 3 * i - j
      dj -= i + 2 * j
    }

    digits[r] = STEP_DIGITS[3 * di + dj + 4]
  }

  Ascent(digits:, base: ijk_normalize(i, j, 0))
}

pure pow7(n: Int) -> Int {
  var value = 1
  for _ in range(n) {
    value *= 7
  }

  value
}

pure hex2d_to_ijk(vx: Float, vy: Float) -> Ijk {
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

  ijk_normalize(i, j, 0)
}

## Whether a base cell is a pentagon.
export pure pentagon_base(base: Int) -> Bool {
  base in PENTAGON_BASES
}

## Whether a pentagon base cell is entered clockwise from a face.
export pure cw_offset_face(base: Int, face: Int) -> Bool {
  for row in PENTAGON_CW_OFFSETS {
    return row[1] == face or row[2] == face when row[0] == base
  }

  false
}

## The icosahedron face that holds a base cell's center.
export pure home_face(base: Int) -> Int {
  BASE_CELL_HOME[base] / 27
}

## The first nonzero digit, or 0.
export pure leading_digit(digits: List[Int]) -> Int {
  for digit in digits {
    return digit when digit != 0
  }

  0
}

## Rotate active digits 60 degrees about the center of a hexagon.
export pure rotate_digits(digits: List[Int], clockwise: Bool) -> List[Int] {
  return [DIGIT_ROTATE_CW[digit] for digit in digits] when clockwise
  [DIGIT_ROTATE_CCW[digit] for digit in digits]
}

## Rotate about a pentagon center, escaping the deleted leading-one subsequence
## exactly as H3 does: the whole index is rotated again after the first nonzero
## digit lands on the k axis, and the digits after it are rotated a second time.
export pure rotate_pentagon_digits(digits: List[Int], clockwise: Bool) -> List[Int] {
  var h = digits
  var found = false
  for r in range(h.len()) {
    if clockwise {
      h[r] = DIGIT_ROTATE_CW[h[r]]
    } else {
      h[r] = DIGIT_ROTATE_CCW[h[r]]
    }

    if ! found and h[r] != 0 {
      found = true
      if leading_digit(h) == 1 {
        h = rotate_digits(h, clockwise)
      }
    }
  }

  h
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

## Whether a valid cell is one of the twelve pentagons of its resolution.
export pure is_pentagon(id: Int) -> Result[Bool, CellError] {
  let c = decode(id)?
  Ok(pentagon_base(c.base) and leading_digit(c.digits) == 0)
}

pure vec3_normalize(x: Float, y: Float, z: Float) -> Vec3 {
  let norm = (x * x + y * y + z * z).sqrt()
  var s = 0.0
  if norm > 0.0 {
    s = 1.0 / norm
  }

  Vec3(x: x * s, y: y * s, z: z * s)
}

pure tangent_basis(p: Vec3) -> Basis {
  let north = vec3_normalize(-p.z * p.x, -p.z * p.y, 1.0 - p.z * p.z)
  let east = Vec3(
    x: north.y * p.z - north.z * p.y,
    y: north.z * p.x - north.x * p.z,
    z: north.x * p.y - north.y * p.x,
  )
  Basis(north:, east:)
}

pure face_center(face: Int) -> Vec3 {
  let center = FACE_CENTERS[face]
  Vec3(x: center[0], y: center[1], z: center[2])
}

pure vec3_to_lat_lng(v: Vec3) -> geo.LatLng {
  geo.LatLng(lat: v.z.atan2((v.x * v.x + v.y * v.y).sqrt()), lng: v.y.atan2(v.x))
}

pure azimuth_rads(p1: Vec3, p: Vec3) -> Float {
  let basis = tangent_basis(p1)
  let dot = p.x * p1.x + p.y * p1.y + p.z * p1.z
  let q = vec3_normalize(p.x - dot * p1.x, p.y - dot * p1.y, p.z - dot * p1.z)
  let east_dot = q.x * basis.east.x + q.y * basis.east.y + q.z * basis.east.z
  let north_dot = q.x * basis.north.x + q.y * basis.north.y + q.z * basis.north.z
  east_dot.atan2(north_dot)
}

pure closest_face(p: Vec3) -> FaceIjkDistance {
  var face = 0
  var sqd = 5.0
  var candidate = 0
  for center in FACE_CENTERS {
    let dx = p.x - center[0]
    let dy = p.y - center[1]
    let dz = p.z - center[2]
    let distance_sq = dx * dx + dy * dy + dz * dz
    if distance_sq < sqd {
      face = candidate
      sqd = distance_sq
    }

    candidate += 1
  }

  FaceIjkDistance(face:, sqd:)
}

pure vec3_to_face_ijk(p: Vec3, res: Int) -> FaceIjk {
  let nearest = closest_face(p)
  let face = nearest.face
  var r = (1.0 - nearest.sqd * 0.5).acos()
  return FaceIjk(face:, c: hex2d_to_ijk(0.0, 0.0)) when r < EPSILON

  var theta = pos_angle_rads(FACE_AXIS_AZ[face] - pos_angle_rads(azimuth_rads(face_center(face), p)))
  if res % 2 == 1 {
    theta = pos_angle_rads(theta - M_AP7_ROT_RADS)
  }

  r = r.tan() * INV_RES0_U_GNOMONIC
  for _ in range(res) {
    r = r * M_SQRT7
  }

  FaceIjk(face:, c: hex2d_to_ijk(r * theta.cos(), r * theta.sin()))
}

pure face_ijk_to_cell(f: FaceIjk, res: Int) -> Result[Cell, CellError] {
  let ascent = ascend(f.c, res)
  let cur = ascent.base
  var digits = ascent.digits
  return Err(Invalid) when cur.i > 2 or cur.j > 2 or cur.k > 2
  let row = f.face * 3 + cur.i
  let col = cur.j * 3 + cur.k
  let base = FACE_IJK_BASE_CELLS[row][col]
  let rotations = FACE_IJK_BASE_CELL_ROTS[row][col]
  if pentagon_base(base) {
    if leading_digit(digits) == 1 {
      digits = rotate_digits(digits, cw_offset_face(base, f.face))
    }

    for _ in range(rotations) {
      digits = rotate_pentagon_digits(digits, false)
    }
  } else {
    for _ in range(rotations) {
      digits = rotate_digits(digits, false)
    }
  }

  Ok(Cell(resolution: res, base:, digits:))
}

# `unit` is 1 on the cell grid and 3 on the substrate grid of cell vertices. Only a
# substrate address can lie on a face edge.
pure adjust_overage(f: FaceIjk, res: Int, pent_leading4: Bool, unit: Int) -> Overage {
  let scale = pow7(res / 2) * unit
  let max_dim = 2 * scale
  var ijk = f.c
  let sum = ijk.i + ijk.j + ijk.k
  return Overage(fijk: f, over: false, edge: unit == 3 and sum == max_dim) when sum <= max_dim

  var quadrant = 0
  if ijk.k > 0 {
    if ijk.j > 0 {
      quadrant = 2
    } else {
      quadrant = 1
      if pent_leading4 {
        let rotated = ijk_rotate_cw(Ijk(i: ijk.i - max_dim, j: ijk.j, k: ijk.k))
        ijk = Ijk(i: rotated.i + max_dim, j: rotated.j, k: rotated.k)
      }
    }
  }

  let orient = FACE_NEIGHBORS[f.face * 3 + quadrant]
  for _ in range(orient[4]) {
    ijk = ijk_rotate_ccw(ijk)
  }

  let moved = ijk_normalize(ijk.i + orient[1] * scale, ijk.j + orient[2] * scale, ijk.k + orient[3] * scale)
  let edge = unit == 3 and moved.i + moved.j + moved.k == max_dim
  Overage(fijk: FaceIjk(orient[0], moved), over: ! edge, edge:)
}

pure cell_to_face_ijk(c: Cell) -> FaceIjk {
  let res = c.resolution
  let pentagon = pentagon_base(c.base)
  var digits = c.digits
  if pentagon and leading_digit(digits) == 5 {
    digits = rotate_digits(digits, true)
  }

  let home = BASE_CELL_HOME[c.base]
  let face = home / 27
  let start = Ijk(i: home % 27 / 9, j: home / 3 % 3, k: home % 3)
  var overage_possible = true
  if ! pentagon and (res == 0 or (start.i == 0 and start.j == 0 and start.k == 0)) {
    overage_possible = false
  }

  var cur = descend(start, digits)
  return FaceIjk(face:, c: cur) when ! overage_possible
  let original = cur
  var adjusted_res = res
  if res % 2 == 1 {
    cur = down_ap7r(cur)
    adjusted_res = res + 1
  }

  var result = adjust_overage(FaceIjk(face:, c: cur), adjusted_res, pentagon and leading_digit(digits) == 4, 1)
  if result.over {
    if pentagon {
      loop {
        let next = adjust_overage(result.fijk, adjusted_res, false, 1)
        break when ! next.over
        result = next
      }
    }

    return FaceIjk(result.fijk.face, up_ap7r(result.fijk.c)) when adjusted_res != res
    return result.fijk
  }

  return FaceIjk(face:, c: original) when adjusted_res != res
  result.fijk
}

pure ijk_to_hex2d(c: Ijk) -> Vec2 {
  let i = c.i - c.k
  let j = c.j - c.k
  Vec2(x: i.float() - 0.5 * j.float(), y: j.float() * M_SQRT3_2)
}

pure hex2d_to_vec3(v: Vec2, face: Int, res: Int, substrate: Bool) -> Vec3 {
  var r = (v.x * v.x + v.y * v.y).sqrt()
  let center = face_center(face)
  return center when r < EPSILON

  var theta = v.y.atan2(v.x)
  for _ in range(res) {
    r = r * M_RSQRT7
  }

  if substrate {
    r = r * M_ONETHIRD
  }

  r = (r * RES0_U_GNOMONIC).atan()
  if ! substrate and res % 2 == 1 {
    theta = pos_angle_rads(theta + M_AP7_ROT_RADS)
  }

  theta = pos_angle_rads(FACE_AXIS_AZ[face] - theta)
  let basis = tangent_basis(center)
  let ct = theta.cos()
  let st = theta.sin()
  let dx = ct * basis.north.x + st * basis.east.x
  let dy = ct * basis.north.y + st * basis.east.y
  let dz = ct * basis.north.z + st * basis.east.z
  let cr = r.cos()
  let sr = r.sin()
  vec3_normalize(cr * center.x + sr * dx, cr * center.y + sr * dy, cr * center.z + sr * dz)
}

## Convert a valid H3 cell index at any resolution to the coordinate at its center.
export pure cell_to_lat_lng(id: Int) -> Result[geo.LatLng, CellError] {
  let c = decode(id)?
  let home = cell_to_face_ijk(c)
  Ok(vec3_to_lat_lng(hex2d_to_vec3(ijk_to_hex2d(home.c), home.face, c.resolution, false)))
}

# The quadrant of `face` that borders `neighbor`: 0 for ij, 1 for ki, 2 for jk. H3
# also falls back to ki, for faces that are not neighbors.
pure neighbor_quadrant(face: Int, neighbor: Int) -> Int {
  return 0 when FACE_NEIGHBORS[face * 3][0] == neighbor
  return 2 when FACE_NEIGHBORS[face * 3 + 2][0] == neighbor
  1
}

# Where the segment from `p0` to `p1` meets the edge of a face in a quadrant.
pure face_edge_intersection(p0: Vec2, p1: Vec2, quadrant: Int, res: Int) -> Vec2 {
  let max_dim = (2 * pow7(res / 2)).float()
  let corner0 = Vec2(x: 3.0 * max_dim, y: 0.0)
  let corner1 = Vec2(x: -1.5 * max_dim, y: 3.0 * M_SQRT3_2 * max_dim)
  let corner2 = Vec2(x: -1.5 * max_dim, y: -3.0 * M_SQRT3_2 * max_dim)
  var p2 = corner2
  var p3 = corner0
  if quadrant == 0 {
    p2 = corner0
    p3 = corner1
  } else if quadrant == 2 {
    p2 = corner1
    p3 = corner2
  }

  let s1x = p1.x - p0.x
  let s1y = p1.y - p0.y
  let s2x = p3.x - p2.x
  let s2y = p3.y - p2.y
  let t = (s2x * (p0.y - p2.y) - s2y * (p0.x - p2.x)) / (-s2x * s1y + s1x * s2y)
  Vec2(x: p0.x + t * s1x, y: p0.y + t * s1y)
}

pure almost_equal(a: Vec2, b: Vec2) -> Bool {
  (a.x - b.x).abs() < FLT_EPSILON and (a.y - b.y).abs() < FLT_EPSILON
}

# Vertex addresses of a cell on the substrate grid, all relative to the cell's own face.
pure substrate_vertices(home: Ijk, res: Int, count: Int) -> List[Ijk] {
  var center = down_ap3r(down_ap3(home))
  var offsets = VERTICES_CLASS_II
  if res % 2 == 1 {
    center = down_ap7r(center)
    offsets = VERTICES_CLASS_III
  }

  [ijk_normalize(center.i + offsets[v][0], center.j + offsets[v][1], center.k + offsets[v][2]) for v in range(count)]
}

pure substrate_point(v: Vec2, face: Int, res: Int) -> geo.LatLng {
  vec3_to_lat_lng(hex2d_to_vec3(v, face, res, true))
}

pure hexagon_boundary(home: FaceIjk, res: Int) -> List[geo.LatLng] {
  let class_iii = res % 2 == 1
  let adjusted_res = res + res % 2
  let vertices = substrate_vertices(home.c, res, 6)
  var last_face = -1
  var last_edge = false
  collect {
    # One extra step finds a crossing on the last side.
    for step in range(7) {
      let vertex = vertices[step % 6]
      let moved = adjust_overage(FaceIjk(home.face, vertex), adjusted_res, false, 3)
      let face = moved.fijk.face
      if class_iii and step > 0 and face != last_face and ! last_edge {
        # The side crosses to another icosahedron face, which bends it at the face edge.
        let from = ijk_to_hex2d(vertices[step - 1])
        let to = ijk_to_hex2d(vertex)
        var other = last_face
        if last_face == home.face {
          other = face
        }

        let crossing = face_edge_intersection(from, to, neighbor_quadrant(home.face, other), adjusted_res)
        if ! almost_equal(from, crossing) and ! almost_equal(to, crossing) {
          yield substrate_point(crossing, home.face, adjusted_res)
        }
      }

      yield substrate_point(ijk_to_hex2d(moved.fijk.c), face, adjusted_res) when step < 6

      last_face = face
      last_edge = moved.edge
    }
  }
}

pure pentagon_boundary(home: FaceIjk, res: Int) -> List[geo.LatLng] {
  let class_iii = res % 2 == 1
  let adjusted_res = res + res % 2
  let vertices = substrate_vertices(home.c, res, 5)
  var last = home
  collect {
    for step in range(6) {
      var moved = adjust_overage(FaceIjk(home.face, vertices[step % 5]), adjusted_res, false, 3)
      while moved.over {
        moved = adjust_overage(moved.fijk, adjusted_res, false, 3)
      }

      let vertex = moved.fijk
      if class_iii and step > 0 {
        # Every side of a class III pentagon crosses an icosahedron edge. Bring this
        # vertex onto the face of the last one and cut the side there.
        let orient = FACE_NEIGHBORS[vertex.face * 3 + neighbor_quadrant(vertex.face, last.face)]
        var c = vertex.c
        for _ in range(orient[4]) {
          c = ijk_rotate_ccw(c)
        }

        let scale = pow7(adjusted_res / 2) * 3
        c = ijk_normalize(c.i + orient[1] * scale, c.j + orient[2] * scale, c.k + orient[3] * scale)
        let face = orient[0]
        let crossing = face_edge_intersection(
          ijk_to_hex2d(last.c),
          ijk_to_hex2d(c),
          neighbor_quadrant(face, vertex.face),
          adjusted_res,
        )
        yield substrate_point(crossing, face, adjusted_res)
      }

      yield substrate_point(ijk_to_hex2d(vertex.c), vertex.face, adjusted_res) when step < 5

      last = vertex
    }
  }
}

## The vertices of a valid H3 cell in radians, counterclockwise and without repeating the
## first, in H3's order. A side of an odd-resolution cell that crosses an icosahedron edge
## has an extra vertex there, so a boundary holds 5 to 10 vertices.
export pure cell_to_boundary(id: Int) -> Result[List[geo.LatLng], CellError] {
  let c = decode(id)?
  let home = cell_to_face_ijk(c)
  return Ok(pentagon_boundary(home, c.resolution)) when is_pentagon(id)
  Ok(hexagon_boundary(home, c.resolution))
}

## Convert a radian coordinate to its containing H3 cell index at a resolution from 0 through 15.
export pure lat_lng_to_cell(g: geo.LatLng, resolution: Int) -> Result[Int, CellError] {
  return Err(UnsupportedResolution) when resolution < 0 or resolution > MAX_RESOLUTION
  return Err(InvalidLatLng) when ! finite_float(g.lat) or ! finite_float(g.lng)

  let cos_lat = g.lat.cos()
  let p = Vec3(x: g.lng.cos() * cos_lat, y: g.lng.sin() * cos_lat, z: g.lat.sin())
  encode(face_ijk_to_cell(vec3_to_face_ijk(p, resolution), resolution)?)
}
