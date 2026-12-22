use cell
use distance

# Distances and paths printed by reference/distance.c from the pinned H3 library: across a
# resolution-0 pentagon, near a resolution-1 pentagon, at resolutions 5 and 8, and a line H3
# can only lay out from its far end.
const PATHS = [
  [
    576495936675512319,
    576531121047601151,
  ],
  [
    585620783674425343,
    585610338313961471,
    585612537337217023,
  ],
  [
    588475665615945727,
    588468518790365183,
    588469618301992959,
    589029269720530943,
    589026520941461503,
    589027620453089279,
  ],
  [
    596941759120932863,
    596957538830778367,
    596957513060974591,
    596957547420712959,
  ],
  [
    612982130542116863,
    612982130546311167,
    612982130636488703,
  ],
  [
    641235181318963239,
    641235181318963255,
    641235181318963599,
  ],
]

test distances_and_paths_match_reference {
  for cells in PATHS {
    let start = cells[0]
    let end = cells[-1]
    assert (distance.grid_distance(start, end) ?? -1) == cells.len() - 1, f"{start} to {end}"
    assert (distance.grid_path(start, end) ?? []) == cells, f"{start} to {end}"
  }

  assert distance.grid_distance(618550906563592191, 618002716956557311) is Ok(12701)
}

test a_cell_is_zero_steps_from_itself {
  let id = 641235181318963239
  assert distance.grid_distance(id, id) is Ok(0)
  assert (distance.grid_path(id, id) ?? []) == [id]
}

test undefined_distances_match_reference {
  for row in [
    {start: 595184902748504063, end: 594971348384612351},
    {start: 595183330790473727, end: 594997161138061311},
  ] {
    assert distance.grid_distance(row.start, row.end) is Err(.Undefined)
    assert distance.grid_path(row.start, row.end) is Err(.Undefined)
  }
}

test invalid_arguments_are_rejected {
  let id = 576495936675512319
  for bad in [0, -1, 580788430070349823, 581113885512171519, 599405990164561918] {
    assert distance.grid_distance(id, bad) is Err(.Invalid)
    assert distance.grid_distance(bad, id) is Err(.Invalid)
    assert distance.grid_path(bad, bad) is Err(.Invalid)
  }

  assert distance.grid_distance(id, 641235181318963239) is Err(.ResolutionMismatch)
  assert distance.grid_path(641235181318963239, id) is Err(.ResolutionMismatch)
}

test a_refused_line_still_has_a_distance {
  # From H3's own tests: neither end can lay out the line.
  let start = 594786733510361087
  let end = 594500250601783295
  assert distance.grid_distance(start, end) is Ok(81)
  assert distance.grid_path(start, end) is Err(.Undefined)
  assert distance.grid_path(end, start) is Err(.Undefined)
}
