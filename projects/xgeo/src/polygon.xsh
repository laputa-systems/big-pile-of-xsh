##! Cells whose centers lie in a polygon, at resolutions 0-15.

# Modified from H3 polyfill.c, polygon.c, polygonAlgos.h, bbox.c and latLng.c.
# Copyright 2016-2023, 2026 Uber Technologies, Inc. Apache-2.0, see LICENSE-H3 and NOTICE-H3.
use cell
use compact
use geo
use hierarchy

## Largest result `polygon_to_cells` returns, whatever limit the caller gives.
export const MAX_CELLS = 1000000

## Largest amount of work `polygon_to_cells` does: one for each vertex and 100 for the geometry
## of every cell it examines on the way down.
export const MAX_WORK = 20000000

## An outer loop and the holes in it, in radians. Loops close themselves and wind either way.
## A side spans less than 180 degrees of longitude: a longer one is taken to cross the
## antimeridian. A loop around a pole is not supported, as in H3, and neither is one that
## crosses the antimeridian and also reaches longitude 0.
export type Polygon = {outer: List[geo.LatLng], holes: List[List[geo.LatLng]] = []}

const PI = 3.141592653589793
const TWO_PI = 6.283185307179586
const HALF_PI = 1.5707963267948966
const DOUBLE_EPSILON = 0.0000000000000002220446049250313

# How far a bounding box is stretched to hold every descendant of a cell. H3 found it by
# exhaustive tests.
const CHILD_SCALE = 1.4

# Longest cell edge at each resolution in radians, from polyfill.c.
const MAX_EDGE_RADS = [
  0.21577206265130,
  0.08308767068495,
  0.03148970436439,
  0.01190662871439,
  0.00450053330908,
  0.00170105523619,
  0.00064293917678,
  0.00024300820659,
  0.00009184847087,
  0.00003471545901,
  0.00001312121017,
  0.00000495935129,
  0.00000187445860,
  0.00000070847876,
  0.00000026777980,
  0.00000010121125,
]

# The cell that holds each pole at each resolution, from polyfill.c.
const NORTH_POLE_CELLS = [
  576495936675512319,
  581021526535438335,
  585523476895367167,
  590027007803260927,
  594530555891023871,
  599034148002201599,
  603537747495354367,
  608041347055615999,
  612544946678792191,
  617048546304851967,
  621552145932189695,
  626055745559531519,
  630559345186898943,
  635062944814269375,
  639566544441639839,
  644070144069010329,
]

const SOUTH_POLE_CELLS = [
  580753245698260991,
  585234855093075967,
  589735705941377023,
  594239030690840575,
  598742604548407295,
  603246196659585023,
  607749795481649151,
  612253395092242431,
  616756994704932863,
  621260594331254783,
  625764193958461439,
  630267793585803263,
  634771393213173247,
  639274992840543487,
  643778592467913927,
  648282192095284420,
]

# Bounds of each resolution-0 cell as north, south, east and west, from polyfill.c. East is
# less than west where a cell crosses the antimeridian.
const BASE_CELL_BOUNDS = [
  [1.52480158339146, 1.20305471830087, -0.60664883654036, 0.00568297271999],
  [1.52480158339146, 1.17872424267511, -0.60664883654036, 2.54046980298264],
  [1.52480158339146, 1.09069387298096, -2.85286053297673, 1.64310689027893],
  [1.41845302535151, 1.01285145697208, 0.00568297271999, -1.16770379632602],
  [1.27950477868453, 0.97226652536306, 0.55556064983494, -0.18229924845326],
  [1.32929586572429, 0.91898920750071, 2.05622344943192, 1.08813154278274],
  [1.32899086063916, 0.94271815376360, -2.29875289606378, 3.01700008041993],
  [1.26020983864103, 0.84291228415618, -0.89971867664861, -1.75967359310997],
  [1.21114673854945, 0.86170600921069, 1.19129757609455, 0.43777608996454],
  [1.21075831414294, 0.83795331049498, -1.72022875779891, -2.43793861727138],
  [1.15546530929588, 0.78982455384253, 2.53659412229266, 1.85709133451243],
  [1.15528445067052, 0.76641428724335, -3.06738507202411, 2.53646110244042],
  [1.10121643537669, 0.71330093663066, 0.09640581900154, -0.52154514518248],
  [1.07042472765165, 0.67603948819406, -0.47984202840088, -1.10306159603090],
  [1.03270228748960, 0.72356358827215, -2.24990138725146, -2.74510220919157],
  [1.01929924623886, 0.65491232835426, 0.63035574240731, 0.03537030096470],
  [1.01786037568858, 0.58827636737638, 1.53192721817065, 0.93672682511233],
  [0.98081434136020, 0.61076063532947, -2.67100636598529, 3.06516463008733],
  [0.98106023192774, 0.58679836571570, 2.02829766214461, 1.51334374970280],
  [0.96374551790056, 0.55186491737474, -1.42976721313659, -1.96852202530104],
  [0.87536136210723, 0.50008952762292, -1.92435613571430, -2.41641343219793],
  [0.88611243445554, 0.52742963716774, -0.95781946324194, -1.47628966305930],
  [0.86881343251986, 0.50770567021439, 1.03236795495839, 0.50347284027426],
  [0.89235638181782, 0.48781264892508, 2.76430302119150, 2.29989716697031],
  [0.82570569254601, 0.52173101741059, 2.30921681461428, 1.93198541828980],
  [0.80599330438546, 0.40150819579319, -3.06417559403240, 2.70079300784409],
  [0.81612079704781, 0.38396800633226, -0.21614378891839, -0.70420149722178],
  [0.75822779851431, 0.39943555383751, -2.34059978084699, -2.82127373822444],
  [0.78861390967531, 0.38742018303868, 0.23115687731652, -0.22599491086066],
  [0.71515840341957, 0.33012478438475, -0.64847976163163, -1.08249728121219],
  [0.70359051048414, 0.29148673180722, 1.71441081857246, 1.28443348381696],
  [0.69190629544818, 0.28808313184381, 0.64863909244647, 0.16372369282557],
  [0.64863235654749, 0.26290420067147, 2.10318098268379, 1.69556122548344],
  [0.65722892279906, 0.28222653310929, 1.30918693285466, 0.87594416271685],
  [0.64750997738584, 0.24149865709850, -1.30272192474556, -1.68708570163242],
  [0.62380174028378, 0.25522080363509, -2.72428423026826, 3.10401473237630],
  [0.64228460410023, 0.21206753429148, -1.67639240992071, -2.11772366767341],
  [0.59919175361146, 0.21620460836570, 2.48592868387690, 2.07350353893591],
  [0.55637406851384, 0.25276557437230, -0.99885388505694, -1.32642489358939],
  [0.55648013300665, 0.15187401321019, 2.87032088421324, 2.44642320475367],
  [0.54603687970450, 0.15589091511369, -2.06789866067060, -2.49091419631961],
  [0.51206347752697, 0.15522020377124, 0.95446767315996, 0.54443262110414],
  [0.49767951537101, 0.10944898890579, -0.04335162263358, -0.42900268178569],
  [0.46538045483671, 0.06029968637720, -0.41240613713421, -0.80603623808166],
  [0.44686891066946, 0.06926857458503, 0.32053284794952, -0.07005748900849],
  [0.43208958202064, 0.07796440938140, -3.06232453079660, 2.80602499990282],
  [0.43103892586713, 0.02927431919853, -2.41589238618422, -2.85735809951951],
  [0.38073727558986, -0.00297016159959, -0.77039553861218, -1.14788248745028],
  [0.39113816687141, -0.01518764903038, 1.49130246958290, 1.14714731736311],
  [0.33421063142418, 0.02526613430348, 1.15141032578749, 0.85000706261644],
  [0.38915669778582, -0.04371359825454, 1.88046353933242, 1.48230231380717],
  [0.33787520825987, -0.04835090128296, -1.12274014380603, -1.49454408844749],
  [0.33601418932337, -0.06675068178541, 2.23792354204464, 1.85723423013211],
  [0.31838318078049, -0.05821955623722, 0.66058854060373, 0.25452572938783],
  [0.33630761471457, -0.07589541031521, -1.47957331741818, -1.85981735718264],
  [0.28924817322870, -0.09150638064667, -1.83561930288569, -2.21855897384292],
  [0.26678632252475, -0.10058088990867, -2.76808651991421, 3.12792953247061],
  [0.29285254112587, -0.13483165093783, 2.61406468380434, 2.20466422911705],
  [0.20150342788824, -0.10279852729762, 0.06881896344365, -0.23925229432978],
  [0.21283813275258, -0.18626835417891, 2.93800440256577, 2.57470747655623],
  [0.19587614179884, -0.17237030304155, -2.16941795427335, -2.55405165906601],
  [0.17237030304155, -0.19587614179884, 0.97217469931645, 0.58754099452378],
  [0.18626835417891, -0.21283813275258, -0.20358825102402, -0.56688517703356],
  [0.10279852729762, -0.20150342788824, -3.07277369014614, 2.90234035926002],
  [0.13483165093783, -0.29285254112587, -0.52752796978545, -0.93692842447275],
  [0.10058088990867, -0.26678632252475, 0.37350613367558, -0.01366312111919],
  [0.09150638064667, -0.28924817322870, 1.30597335070410, 0.92303367974687],
  [0.07589541031521, -0.33630761471457, 1.66201933617161, 1.28177529640715],
  [0.05821955623722, -0.31838318078049, -2.48100411298606, -2.88706692420196],
  [0.06675068178541, -0.33601418932337, -0.90366911154516, -1.28435842345769],
  [0.04835090128296, -0.33787520825987, 2.01885250978376, 1.64704856514230],
  [0.04371359825454, -0.38915669778582, -1.26112911425737, -1.65929033978262],
  [-0.02526613430348, -0.33421063142418, -1.99018232780231, -2.29158559097336],
  [0.01518764903038, -0.39113816687140, -1.65029018400690, -1.99444533622668],
  [0.00297016159959, -0.38073727558986, 2.37119711497761, 1.99371016613951],
  [-0.02927431919853, -0.43103892586713, 0.72570026740558, 0.28423455407029],
  [-0.07796440938140, -0.43208958202064, 0.07926812279319, -0.33556765368697],
  [-0.06926857458503, -0.44686891066946, -2.82105980564027, 3.07153516458131],
  [-0.06029968637720, -0.46538045483671, 2.72918651645558, 2.33555641550814],
  [-0.10944898890579, -0.49767951537101, 3.09824103095621, 2.71258997180410],
  [-0.15522020377124, -0.51206347752697, -2.18712498042983, -2.59716003248565],
  [-0.15589091511369, -0.54603687970450, 1.07369399291919, 0.65067845727018],
  [-0.15187401321019, -0.55648013300665, -0.27127176937655, -0.69516944883612],
  [-0.25276557437230, -0.55637406851385, 2.14273876853285, 1.81516776000041],
  [-0.21620460836570, -0.59919175361146, -0.65566396971290, -1.06808911465388],
  [-0.21206753429148, -0.64228460410023, 1.46520024366909, 1.02386898591638],
  [-0.25522080363509, -0.62380174028378, 0.41730842332153, -0.03757792121350],
  [-0.24149865709850, -0.64750997738584, 1.83887072884423, 1.45450695195737],
  [-0.28222653310929, -0.65722892279906, -1.83240572073513, -2.26564849087294],
  [-0.26290420067147, -0.64863235654749, -1.03841167090601, -1.44603142810635],
  [-0.28808313184381, -0.69190629544818, -2.49295356114332, -2.97786896076422],
  [-0.29148673180722, -0.70359051048414, -1.42718183501734, -1.85715916977284],
  [-0.33012478438475, -0.71515840341957, 2.49311289195816, 2.05909537237761],
  [-0.38742018303868, -0.78861390967531, -2.91043577627328, 2.91559774272914],
  [-0.39943555383751, -0.75822779851431, 0.80099287274280, 0.32031891536535],
  [-0.38396800633226, -0.81612079704781, 2.92544886467140, 2.43739115636801],
  [-0.40150819579319, -0.80599330438546, 0.07741705955739, -0.44079964574570],
  [-0.52173101741059, -0.82570569254601, -0.83237583897551, -1.20960723529999],
  [-0.48781264892508, -0.89235638181782, -0.37728963239830, -0.84169548661948],
  [-0.50770567021439, -0.86881343251986, -2.10922469863141, -2.63811981331554],
  [-0.52742963716774, -0.88611243445554, 2.18377319034785, 1.66530299053050],
  [-0.50008952762292, -0.87536136210723, 1.21723651787549, 0.72517922139186],
  [-0.55186491737474, -0.96374551790056, 1.71182544045320, 1.17307062828876],
  [-0.58679836571570, -0.98106023192774, -1.11329499144518, -1.62824890388699],
  [-0.61076063532947, -0.98081434136020, 0.47058628760450, -0.07642802350246],
  [-0.58827636737638, -1.01786037568858, -1.60966543541914, -2.20486582847747],
  [-0.65491232835426, -1.01929924623886, -2.51123691118248, -3.10622235262510],
  [-0.72356358827215, -1.03270228748960, 0.89169126633833, 0.39649044439822],
  [-0.67603948819406, -1.07042472765165, 2.66175062518892, 2.03853105755889],
  [-0.71330093663066, -1.10121643537669, -3.04518683458825, 2.62004750840731],
  [-0.76641428724335, -1.15528445067052, 0.07420758156568, -0.60513155114938],
  [-0.78982455384253, -1.15546530929588, -0.60499853129713, -1.28450131907736],
  [-0.83795331049498, -1.21075831414294, 1.42136389579088, 0.70365403631841],
  [-0.86170600921069, -1.21114673854945, -1.95029507749525, -2.70381656362525],
  [-0.84291228415618, -1.26020983864103, 2.24187397694118, 1.38191906047983],
  [-0.94271815376360, -1.32899086063916, 0.84283975752601, -0.12459257316986],
  [-0.91898920750071, -1.32929586572429, -1.08536920415787, -2.05346111080706],
  [-0.97226652536306, -1.27950477868453, -2.58603200375485, 2.95929340513654],
  [-1.01285145697208, -1.41845302535151, -3.13590968086981, 1.97388885726377],
  [-1.09069387298096, -1.52480158339146, 0.28873212061306, -1.49848576331087],
  [-1.17872424267511, -1.52480158339146, 2.53494381704943, -0.60112285060716],
  [-1.20305471830087, -1.52480158339146, -0.60112285060716, 2.53494381704943],
]

# Bounds in radians. East is less than west for a box across the antimeridian.
type Box = {north: Float, south: Float, east: Float, west: Float}

# A side from its lower to its upper end. Longitudes are east of 0 when the loop crosses the
# antimeridian.
type Side = {south: Float, south_lng: Float, north: Float, north_lng: Float}

type Loop = {vertices: List[geo.LatLng], box: Box, sides: List[Side]}

# Longitude shifts that bring two boxes into one range: 1 moves west longitudes east by a
# full turn, -1 moves east longitudes west, 0 leaves them.
type Shifts = {first: Int, second: Int}

pure crosses_antimeridian(box: Box) -> Bool {
  box.east < box.west
}

pure shifted(lng: Float, shift: Int) -> Float {
  return lng + TWO_PI when shift > 0 and lng < 0.0
  return lng - TWO_PI when shift < 0 and lng > 0.0
  lng
}

pure shifts(a: Box, b: Box) -> Shifts {
  let a_crosses = crosses_antimeridian(a)
  let b_crosses = crosses_antimeridian(b)
  return Shifts(first: 0, second: 0) when ! a_crosses and ! b_crosses
  return Shifts(first: 1, second: 1) when a_crosses and b_crosses
  let trends_east = a.west - b.east < b.west - a.east
  if a_crosses {
    return Shifts(first: 1, second: 0) when trends_east
    return Shifts(first: -1, second: 0)
  }

  return Shifts(first: 0, second: -1) when trends_east
  Shifts(first: 0, second: 1)
}

pure overlaps(a: Box, b: Box) -> Bool {
  return false when a.north < b.south or a.south > b.north
  let by = shifts(a, b)
  shifted(a.east, by.first) >= shifted(b.west, by.second) and shifted(a.west, by.first) <= shifted(b.east, by.second)
}

pure contains_box(a: Box, b: Box) -> Bool {
  return false when a.north < b.north or a.south > b.south
  let by = shifts(a, b)
  shifted(a.west, by.first) <= shifted(b.west, by.second) and shifted(a.east, by.first) >= shifted(b.east, by.second)
}

pure loop_box(vertices: List[geo.LatLng]) -> Box {
  return Box(north: 0.0, south: 0.0, east: 0.0, west: 0.0) when vertices.is_empty()
  var north = -HALF_PI
  var south = HALF_PI
  var east = -PI
  var west = PI
  var least_east = TWO_PI
  var most_west = -TWO_PI
  var crosses = false
  var last = vertices[-1]
  for vertex in vertices {
    if vertex.lat > north { north = vertex.lat }
    if vertex.lat < south { south = vertex.lat }
    if vertex.lng > east { east = vertex.lng }
    if vertex.lng < west { west = vertex.lng }
    if vertex.lng > 0.0 and vertex.lng < least_east { least_east = vertex.lng }
    if vertex.lng < 0.0 and vertex.lng > most_west { most_west = vertex.lng }
    if (vertex.lng - last.lng).abs() > PI { crosses = true }
    last = vertex
  }

  return Box(north:, south:, east: most_west, west: least_east) when crosses
  Box(north:, south:, east:, west:)
}

pure make_loop(vertices: List[geo.LatLng]) -> Loop {
  let box = loop_box(vertices)
  var shift = 0
  if crosses_antimeridian(box) {
    shift = 1
  }

  let sides = collect {
    for index in range(vertices.len()) {
      let a = vertices[index]
      let b = vertices[(index + 1) % vertices.len()]
      if a.lat > b.lat {
        yield Side(south: b.lat, south_lng: shifted(b.lng, shift), north: a.lat, north_lng: shifted(a.lng, shift))
      } else {
        yield Side(south: a.lat, south_lng: shifted(a.lng, shift), north: b.lat, north_lng: shifted(b.lng, shift))
      }
    }
  }
  Loop(vertices:, box:, sides:)
}

# Count the sides that a ray toward the east crosses. The point moves by the smallest step
# off a vertex it is level with, exactly as in H3, because cell centers can hit one.
pure in_loop(area: Loop, point: geo.LatLng) -> Bool {
  let box = area.box
  let crosses = crosses_antimeridian(box)
  return false when point.lat < box.south or point.lat > box.north
  if crosses {
    return false when point.lng < box.west and point.lng > box.east
  } else {
    return false when point.lng < box.west or point.lng > box.east
  }

  var lat = point.lat
  var lng = point.lng
  if crosses and lng < 0.0 {
    lng += TWO_PI
  }

  var inside = false
  for side in area.sides {
    if lat == side.south or lat == side.north {
      lat += DOUBLE_EPSILON
    }

    if lat >= side.south and lat <= side.north {
      if side.south_lng == lng or side.north_lng == lng {
        lng -= DOUBLE_EPSILON
      }

      let ratio = (lat - side.south) / (side.north - side.south)
      var crossing = side.south_lng + (side.north_lng - side.south_lng) * ratio
      if crosses and crossing < 0.0 {
        crossing += TWO_PI
      }

      if crossing > lng {
        inside = ! inside
      }
    }
  }

  inside
}

pure in_polygon(outer: Loop, holes: List[Loop], point: geo.LatLng) -> Bool {
  return false when ! in_loop(outer, point)
  for hole in holes {
    return false when in_loop(hole, point)
  }

  true
}

pure lines_cross(a1: geo.LatLng, a2: geo.LatLng, b1: geo.LatLng, b2: geo.LatLng) -> Bool {
  let a_lat = a2.lat - a1.lat
  let a_lng = a2.lng - a1.lng
  let b_lat = b2.lat - b1.lat
  let b_lng = b2.lng - b1.lng
  let scale = b_lng * a_lat - b_lat * a_lng
  return false when scale == 0.0
  let lat = a1.lat - b1.lat
  let lng = a1.lng - b1.lng
  let along_a = (b_lat * lng - b_lng * lat) / scale
  return false when along_a < 0.0 or along_a > 1.0
  let along_b = (a_lat * lng - a_lng * lat) / scale
  along_b >= 0.0 and along_b <= 1.0
}

pure corners(box: Box) -> List[geo.LatLng] {
  [
    geo.LatLng(lat: box.north, lng: box.east),
    geo.LatLng(lat: box.north, lng: box.west),
    geo.LatLng(lat: box.south, lng: box.west),
    geo.LatLng(lat: box.south, lng: box.east),
  ]
}

pure loop_crosses_box(area: Loop, box: Box) -> Bool {
  return false when area.vertices.is_empty() or ! overlaps(area.box, box)
  let by = shifts(area.box, box)
  let east = shifted(box.east, by.second)
  let west = shifted(box.west, by.second)
  let box_corners = [geo.LatLng(lat: corner.lat, lng: shifted(corner.lng, by.second)) for corner in corners(box)]
  for index in range(area.vertices.len()) {
    let a = area.vertices[index]
    let b = area.vertices[(index + 1) % area.vertices.len()]
    let a_lng = shifted(a.lng, by.first)
    let b_lng = shifted(b.lng, by.first)
    let apart = (a.lat >= box.north and b.lat >= box.north)
      or (a.lat <= box.south and b.lat <= box.south)
      or (a_lng <= west and b_lng <= west)
      or (a_lng >= east and b_lng >= east)
    if ! apart {
      let from = geo.LatLng(lat: a.lat, lng: a_lng)
      let to = geo.LatLng(lat: b.lat, lng: b_lng)
      for corner in range(4) {
        return true when lines_cross(from, to, box_corners[corner], box_corners[(corner + 1) % 4])
      }
    }
  }

  false
}

pure polygon_holds_box(outer: Loop, holes: List[Loop], box: Box) -> Bool {
  return false when ! contains_box(outer.box, box)
  let points = corners(box)
  return false when ! in_polygon(outer, holes, points[0]) or loop_crosses_box(outer, box)
  let area = {...make_loop(points), box: box}
  for hole in holes {
    return false when in_loop(area, hole.vertices[0]) or loop_crosses_box(hole, box)
  }

  true
}

pure wrapped(lng: Float) -> Float {
  return lng - TWO_PI when lng > PI
  return lng + TWO_PI when lng < -PI
  lng
}

# Bounds that hold every descendant of a cell.
pure descendants_box(id: Int, resolution: Int) -> Result[Box, cell.CellError] {
  var north = 0.0
  var south = 0.0
  var east = 0.0
  var west = 0.0
  if resolution == 0 {
    let bounds = BASE_CELL_BOUNDS[id.word_shr(45).word_and(127)]
    north = bounds[0]
    south = bounds[1]
    east = bounds[2]
    west = bounds[3]
  } else {
    let center = cell.cell_to_lat_lng(id)?
    let reach = MAX_EDGE_RADS[resolution]
    let stretch = 1.0 / center.lat.cos()
    north = center.lat + reach
    south = center.lat - reach
    east = center.lng + reach * stretch
    west = center.lng - reach * stretch
  }

  var width = east - west
  if east < west {
    width = east - west + TWO_PI
  }

  let height = north - south
  let lat_margin = (height * CHILD_SCALE - height) * 0.5
  let lng_margin = (width * CHILD_SCALE - width) * 0.5
  north += lat_margin
  south -= lat_margin
  if north > HALF_PI or id == NORTH_POLE_CELLS[resolution] {
    north = HALF_PI
  }

  if south < -HALF_PI or id == SOUTH_POLE_CELLS[resolution] {
    south = -HALF_PI
  }

  # Around a pole the box is the whole circle.
  return Ok(Box(north:, south:, east: PI, west: -PI)) when north == HALF_PI or south == -HALF_PI
  Ok(Box(north:, south:, east: wrapped(east + lng_margin), west: wrapped(west - lng_margin)))
}

pure on_sphere(vertex: geo.LatLng) -> Bool {
  vertex.lat.abs() <= HALF_PI and vertex.lng.abs() <= PI
}

# Longitude turns a full circle only along a loop around a pole.
pure around_pole(vertices: List[geo.LatLng]) -> Bool {
  return false when vertices.is_empty()
  var turned = 0.0
  var last = vertices[-1]
  for vertex in vertices {
    turned += wrapped(vertex.lng - last.lng)
    last = vertex
  }

  turned.abs() > PI
}

# A loop across the antimeridian is measured in longitudes from 0 to 360 degrees. One that also
# touches or crosses longitude 0 does not fit there, and H3 returns wrong cells for it.
pure reaches_both_meridians(vertices: List[geo.LatLng]) -> Bool {
  return false when vertices.is_empty()
  var antimeridian = false
  var zero = false
  var last = vertices[-1]
  for vertex in vertices {
    if (vertex.lng - last.lng).abs() > PI {
      antimeridian = true
    } else if vertex.lng * last.lng <= 0.0 {
      zero = true
    }

    last = vertex
  }

  antimeridian and zero
}

## The cells whose centers lie in a polygon, in ascending order. More than `max_cells` of them
## give `TooManyCells` before they are listed. A vertex that is not a latitude within 90 and a
## longitude within 180 degrees gives `InvalidLatLng`. A loop around a pole, or one that crosses
## the antimeridian and also reaches longitude 0, gives `InvalidPolygon`. A polygon with too
## many vertices for its extent and resolution gives `TooMuchWork`. Holes without a vertex are
## ignored.
export pure polygon_to_cells(polygon: Polygon, resolution: Int, max_cells: Int) -> Result[List[Int], cell.CellError] {
  fail .UnsupportedResolution when resolution < 0 or resolution > 15
  let rings = [polygon.outer] + [vertices for vertices in polygon.holes if ! vertices.is_empty()]
  for vertices in rings {
    for vertex in vertices {
      fail .InvalidLatLng unless on_sphere(vertex)
    }
  }

  for vertices in rings {
    fail .InvalidPolygon when around_pole(vertices) or reaches_both_meridians(vertices)
  }

  fail .TooManyCells when max_cells < 0 or max_cells > MAX_CELLS
  return Ok([]) when polygon.outer.is_empty()
  let cell_work = ([vertices.len() for vertices in rings] |> sum) + 100
  fail .TooMuchWork when BASE_CELL_BOUNDS.len() * cell_work > MAX_WORK
  let outer = make_loop(polygon.outer)
  let holes = [make_loop(vertices) for vertices in rings[1..]]

  # Go down one resolution at a time. A cell whose descendants are all inside is set aside,
  # one whose descendants may be inside is replaced by its children.
  var whole = []
  var total = 0
  var work = 0
  var candidates = [cell.encode(cell.Cell(resolution: 0, base:, digits: []))? for base in range(122)]
  for level in range(resolution) {
    work += candidates.len() * cell_work
    fail .TooMuchWork when work > MAX_WORK
    let next: List[Int] = collect {
      for id in candidates {
        let box = descendants_box(id, level)?
        if overlaps(outer.box, box) {
          if polygon_holds_box(outer, holes, box) {
            total += hierarchy.cell_to_children_size(id, resolution)?
            fail .TooManyCells when total > max_cells
            whole += [id]
          } else {
            for child in hierarchy.cell_to_children(id, level + 1)? {
              yield child
            }
          }
        }
      }
    }

    candidates = next
  }

  work += candidates.len() * cell_work
  fail .TooMuchWork when work > MAX_WORK
  let single: List[Int] = collect {
    for id in candidates {
      if in_polygon(outer, holes, cell.cell_to_lat_lng(id)?) {
        total += 1
        fail .TooManyCells when total > max_cells
        yield id
      }
    }
  }

  let listed = compact.uncompact_cells(whole, resolution)?
  Ok(listed + single |> sort |> collect())
}
