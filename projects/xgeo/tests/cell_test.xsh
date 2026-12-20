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
