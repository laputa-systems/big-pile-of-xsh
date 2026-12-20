use cell

test reference_valid_index {
  if let Ok(c) = cell.decode(599405990164561919) {
    assert c.resolution == 5
    assert c.base == 12
    assert c.digits == [1, 1, 1, 1, 1]
  } else {
    assert false
  }
}

test reference_pentagons {
  if let Ok(c) = cell.decode(579908820768129023) {
    assert c.resolution == 0
    assert c.base == 97
    assert c.digits == []
  } else {
    assert false
  }

  if let Ok(c) = cell.decode(581109487465660415) {
    assert c.base == 4
    assert c.digits == [0]
  } else {
    assert false
  }
}

test malformed_indices {
  for id in [0, -1, 599405990164561918, 599405996607012863, 580788430070349823, 581113885512171519] {
    if let Ok(_) = cell.decode(id) {
      assert false
    }
  }
}

test encode_components {
  assert cell.encode(cell.Cell(resolution: 0, base: 97, digits: [])) is Ok(579908820768129023)
  assert cell.encode(cell.Cell(resolution: 5, base: 12, digits: [1, 1, 1, 1, 1])) is Ok(599405990164561919)
  assert cell.encode(cell.Cell(resolution: 1, base: 4, digits: [0])) is Ok(581109487465660415)
}

test reject_inconsistent_components {
  for c in [
    cell.Cell(resolution: -1, base: 0, digits: []),
    cell.Cell(resolution: 0, base: 122, digits: []),
    cell.Cell(resolution: 0, base: -1, digits: []),
    cell.Cell(resolution: 0, base: 1, digits: [0]),
    cell.Cell(resolution: 1, base: 1, digits: []),
    cell.Cell(resolution: 1, base: 1, digits: [7]),
    cell.Cell(resolution: 1, base: 1, digits: [-1]),
    cell.Cell(resolution: 16, base: 1, digits: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
  ] {
    assert cell.encode(c) is Err(.Invalid)
  }
}

test deleted_direction_only_before_leaving_pentagon {
  for base in [4, 14, 24, 38, 49, 58, 63, 72, 83, 97, 107, 117] {
    assert cell.encode(cell.Cell(resolution: 3, base:, digits: [0, 0, 1])) is Err(.Invalid)
    assert cell.encode(cell.Cell(resolution: 3, base:, digits: [0, 2, 1])) is Ok(_)
  }
}

test resolution_fifteen_poles_and_antimeridian {
  let north = cell.Cell(resolution: 15, base: 1, digits: [4, 4, 6, 1, 0, 6, 3, 5, 2, 6, 0, 1, 6, 3, 1])
  assert cell.encode(north) is Ok(644070144069010329)
  let south = cell.Cell(resolution: 15, base: 121, digits: [2, 2, 3, 4, 0, 1, 6, 0, 3, 2, 0, 6, 3, 0, 4])
  assert cell.encode(south) is Ok(648282192095284420)
  let east = cell.Cell(resolution: 15, base: 63, digits: [2, 6, 5, 3, 4, 4, 2, 0, 6, 5, 4, 5, 6, 5, 0])
  assert cell.encode(east) is Ok(646243831017819048)
  let west = cell.Cell(resolution: 15, base: 63, digits: [2, 6, 5, 3, 4, 4, 2, 0, 6, 6, 6, 4, 3, 0, 1])
  assert cell.encode(west) is Ok(646243831017859265)
}
