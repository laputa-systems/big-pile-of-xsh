use cell
use geo
use polygon

# Loops in radians with cells and counts printed by reference/coverage.c from the pinned H3
# library. The San Francisco loops are from H3's own tests.
const SAN_FRANCISCO = [
  geo.LatLng(lat: 0.659966917655, lng: -2.1364398519396),
  geo.LatLng(lat: 0.6595011102219, lng: -2.1359434279405),
  geo.LatLng(lat: 0.6583348114025, lng: -2.1354884206045),
  geo.LatLng(lat: 0.6581220034068, lng: -2.1382437718946),
  geo.LatLng(lat: 0.6594479998527, lng: -2.1384597563896),
  geo.LatLng(lat: 0.6599990002976, lng: -2.1376771158464),
]

const HOLE = [
  geo.LatLng(lat: 0.6595072188743, lng: -2.1371053983433),
  geo.LatLng(lat: 0.6591482046471, lng: -2.1373141048153),
  geo.LatLng(lat: 0.6592295020837, lng: -2.1365222838402),
]

# 40 degrees of latitude and 60 of longitude around 0 north 180 east.
const PACIFIC = [
  geo.LatLng(lat: -0.3490658503988659, lng: 2.6179938779914944),
  geo.LatLng(lat: -0.3490658503988659, lng: -2.6179938779914944),
  geo.LatLng(lat: 0.3490658503988659, lng: -2.6179938779914944),
  geo.LatLng(lat: 0.3490658503988659, lng: 2.6179938779914944),
]

const LIMIT = polygon.MAX_CELLS

pure count(area: polygon.Polygon, resolution: Int) -> Int {
  (polygon.polygon_to_cells(area, resolution, LIMIT) ?? [-1]).len()
}

test city_and_hole_match_reference {
  assert count(polygon.Polygon(SAN_FRANCISCO), 9) == 1253
  assert count(polygon.Polygon(outer: SAN_FRANCISCO, holes: [HOLE]), 9) == 1214
}

test antimeridian_box_matches_reference {
  let area = polygon.Polygon(PACIFIC)
  assert (polygon.polygon_to_cells(area, 0, LIMIT) ?? []) == [
    578079233419509759,
    578114417791598591,
    578466261512486911,
    578571814628753407,
    578712552117108735,
    578888473977552895,
    579205133326352383,
    579275502070530047,
  ]
  assert count(area, 1) == 48
  assert count(area, 2) == 351
  assert count(area, 3) == 2452
}

test small_loop_by_the_north_pole_matches_reference {
  let area = polygon.Polygon(
    [
      geo.LatLng(lat: 1.5707651460977523, lng: -0.29012328334377352),
      geo.LatLng(lat: 1.5707482930579879, lng: -0.46360134323726093),
      geo.LatLng(lat: 1.5707564712904134, lng: -0.82631505062017629),
      geo.LatLng(lat: 1.5707768948260392, lng: -1.0445716918609498),
    ],
  )
  assert (polygon.polygon_to_cells(area, 11, LIMIT) ?? []) == [
    626055745559498751,
    626055745559502847,
    626055745559506943,
    626055745559511039,
    626055745559519231,
  ]
}

test the_limit_is_exact {
  let area = polygon.Polygon(PACIFIC)
  assert (polygon.polygon_to_cells(area, 2, 351) ?? []).len() == 351
  assert polygon.polygon_to_cells(area, 2, 350) is Err(.TooManyCells)
  assert polygon.polygon_to_cells(area, 0, -1) is Err(.TooManyCells)
  assert polygon.polygon_to_cells(area, 0, LIMIT + 1) is Err(.TooManyCells)
  assert polygon.polygon_to_cells(area, 15, LIMIT) is Err(.TooManyCells)
}

test loops_without_area_hold_nothing {
  for size in range(3) {
    assert (polygon.polygon_to_cells(polygon.Polygon(HOLE[..size]), 9, LIMIT) ?? [1]).is_empty()
  }
}

test invalid_polygons_are_rejected {
  let area = polygon.Polygon(SAN_FRANCISCO)
  assert polygon.polygon_to_cells(area, -1, LIMIT) is Err(.UnsupportedResolution)
  assert polygon.polygon_to_cells(area, 16, LIMIT) is Err(.UnsupportedResolution)
  for vertex in [
    geo.LatLng(lat: 1.6, lng: 0.0),
    geo.LatLng(lat: 0.0, lng: -3.2),
    geo.LatLng(lat: 1.0e308 * 10.0, lng: 0.0),
  ] {
    assert polygon.polygon_to_cells(polygon.Polygon(SAN_FRANCISCO + [vertex]), 5, LIMIT) is Err(.InvalidLatLng)
    assert polygon.polygon_to_cells({...area, holes: [HOLE + [vertex]]}, 5, LIMIT) is Err(.InvalidLatLng)
  }

  let cap = [geo.LatLng(lat: 1.4, lng: index.float() * 1.5 - 3.0) for index in range(5)]
  assert polygon.polygon_to_cells(polygon.Polygon(cap), 3, LIMIT) is Err(.InvalidPolygon)
  assert polygon.polygon_to_cells({...area, holes: [cap]}, 3, LIMIT) is Err(.InvalidPolygon)
  let crowded = [SAN_FRANCISCO[index % 6] for index in range(170000)]
  assert polygon.polygon_to_cells(polygon.Polygon(crowded), 3, LIMIT) is Err(.TooMuchWork)
}

# Thirty degrees of latitude from 170 east across the antimeridian to `end` degrees of longitude.
pure wide_box(end: Float) -> List[geo.LatLng] {
  let corners = [[0.0, 170.0], [0.0, -90.0], [0.0, end], [30.0, end], [30.0, -90.0], [30.0, 170.0]]
  [geo.LatLng(lat: geo.degs_to_rads(corner[0]), lng: geo.degs_to_rads(corner[1])) for corner in corners]
}

test loop_over_the_antimeridian_must_stay_clear_of_longitude_zero {
  assert count(polygon.Polygon(wide_box(-1.0)), 1) == 108
  assert count(polygon.Polygon(wide_box(-1.0)), 2) == 772
  assert count(polygon.Polygon(wide_box(-0.000000001)), 1) == 109
  assert count(polygon.Polygon(wide_box(-0.000000001)), 2) == 777

  # The same shapes seen from the other side, and one that reaches 0 between two vertices.
  let mirrored = [geo.LatLng(lat: vertex.lat, lng: -vertex.lng) for vertex in wide_box(0.0)]
  let small = polygon.Polygon(SAN_FRANCISCO)
  for ring in [wide_box(0.0), wide_box(-0.0), wide_box(0.000000001), wide_box(1.0), mirrored] {
    assert polygon.polygon_to_cells(polygon.Polygon(ring), 1, LIMIT) is Err(.InvalidPolygon)
    assert polygon.polygon_to_cells({...small, holes: [ring]}, 1, LIMIT) is Err(.InvalidPolygon)
  }

  # Longitude 0 alone and the antimeridian in another loop are no obstacle.
  let around_zero = [geo.LatLng(lat: vertex.lat, lng: vertex.lng + 2.2) for vertex in SAN_FRANCISCO]
  assert count(polygon.Polygon(outer: PACIFIC, holes: [around_zero]), 1) == 48
}

test empty_holes_cost_nothing {
  let holes: List[List[geo.LatLng]] = [[] for _ in range(100000)]
  assert count(polygon.Polygon(outer: SAN_FRANCISCO, holes:), 9) == 1253
  assert count(polygon.Polygon(outer: SAN_FRANCISCO, holes: holes + [HOLE]), 9) == 1214
}
