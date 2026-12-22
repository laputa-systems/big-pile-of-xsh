use cell
use hierarchy

# Goldens printed by reference/hierarchy.c from the pinned H3 library.
const PENTAGON_RES1 = 581109487465660415
const PENTAGON_RES7 = 608126687200149503
const HEXAGON_RES8 = 612102521313296383

test pentagon_parents_and_children_match_reference {
  assert hierarchy.cell_to_parent(PENTAGON_RES7, 0) is Ok(576636674163867647)
  assert hierarchy.cell_to_parent(PENTAGON_RES7, 6) is Ok(603623087690219519)
  assert hierarchy.cell_to_parent(PENTAGON_RES7, 7) is Ok(608126687200149503)
  assert hierarchy.cell_to_center_child(PENTAGON_RES7, 7) is Ok(608126687200149503)
  assert hierarchy.cell_to_center_child(PENTAGON_RES7, 15) is Ok(644155484202336256)
  assert hierarchy.cell_to_children_size(PENTAGON_RES7, 7) is Ok(1)
  assert hierarchy.cell_to_children_size(PENTAGON_RES7, 8) is Ok(6)
  assert hierarchy.cell_to_children_size(PENTAGON_RES7, 9) is Ok(41)
  assert hierarchy.cell_to_children_size(PENTAGON_RES7, 15) is Ok(4804001)
  if let Ok(cells) = hierarchy.cell_to_children(PENTAGON_RES1, 2) {
    assert cells == [
      585609238802333695,
      585610338313961471,
      585610888069775359,
      585611437825589247,
      585611987581403135,
      585612537337217023,
    ]
  } else {
    assert false
  }
}

test hexagon_parents_and_children_match_reference {
  assert hierarchy.cell_to_parent(HEXAGON_RES8, 0) is Ok(580612508209905663)
  assert hierarchy.cell_to_parent(HEXAGON_RES8, 4) is Ok(598591730937233407)
  assert hierarchy.cell_to_center_child(HEXAGON_RES8, 15) is Ok(648131318315483136)
  assert hierarchy.cell_to_children_size(HEXAGON_RES8, 14) is Ok(823543)
  assert hierarchy.cell_to_children_size(HEXAGON_RES8, 15) is Ok(5764801)
}

test child_positions_match_reference {
  for row in [
    {position: 0, resolution: 15, child: 644155484202336256},
    {position: 1, resolution: 15, child: 644155484202336258},
    {position: 94197649006, resolution: 15, child: 644156641213896912},
    {position: 565185894040, resolution: 15, child: 644159253956488630},
    {position: 47, resolution: 4, child: 594617047942430719},
    {position: 285, resolution: 4, child: 594619659282546687},
  ] {
    if let Ok(child) = hierarchy.child_pos_to_cell(row.position, PENTAGON_RES1, row.resolution) {
      assert child == row.child
      if let Ok(position) = hierarchy.cell_to_child_pos(child, 1) {
        assert position == row.position
      } else {
        assert false
      }
    } else {
      assert false
    }
  }

  for position in [-1, 286] {
    assert hierarchy.child_pos_to_cell(position, PENTAGON_RES1, 4) is Err(.InvalidPosition)
  }
}

test every_child_is_valid_unique_and_knows_its_place {
  for parent in [PENTAGON_RES1, PENTAGON_RES7, HEXAGON_RES8] {
    let resolution = parent.word_shr(52).word_and(15)
    if let Ok(cells) = hierarchy.cell_to_children(parent, resolution + 3) {
      assert (hierarchy.cell_to_children_size(parent, resolution + 3) ?? -1) == cells.len()
      var last = 0
      var position = 0
      for child in cells {
        assert child > last
        assert (hierarchy.cell_to_parent(child, resolution) ?? -1) == parent
        assert (hierarchy.cell_to_child_pos(child, resolution) ?? -1) == position
        assert (hierarchy.child_pos_to_cell(position, parent, resolution + 3) ?? -1) == child
        last = child
        position += 1
      }
    } else {
      assert false
    }
  }
}

test pentagons_are_recognized {
  assert cell.is_pentagon(PENTAGON_RES7) is Ok(true)
  assert cell.is_pentagon(HEXAGON_RES8) is Ok(false)
  assert cell.is_pentagon(585610338313961471) is Ok(false)
  assert cell.is_pentagon(0) is Err(.Invalid)
}

test resolution_errors_match_reference {
  for resolution in [-1, 16] {
    assert hierarchy.cell_to_parent(PENTAGON_RES7, resolution) is Err(.UnsupportedResolution)
    assert hierarchy.cell_to_child_pos(PENTAGON_RES7, resolution) is Err(.UnsupportedResolution)
    assert hierarchy.child_pos_to_cell(0, PENTAGON_RES7, resolution) is Err(.UnsupportedResolution)
  }

  for resolution in [-1, 6, 16] {
    assert hierarchy.cell_to_children_size(PENTAGON_RES7, resolution) is Err(.UnsupportedResolution)
    assert hierarchy.cell_to_children(PENTAGON_RES7, resolution) is Err(.UnsupportedResolution)
    assert hierarchy.cell_to_center_child(PENTAGON_RES7, resolution) is Err(.UnsupportedResolution)
  }

  assert hierarchy.cell_to_parent(PENTAGON_RES7, 8) is Err(.ResolutionMismatch)
  assert hierarchy.cell_to_child_pos(PENTAGON_RES7, 8) is Err(.ResolutionMismatch)
  assert hierarchy.child_pos_to_cell(0, PENTAGON_RES7, 6) is Err(.ResolutionMismatch)
}

test invalid_cells_are_rejected {
  # Base cell 122, a deleted pentagon direction, an unused digit that is not 7, a directed edge, high bit set.
  for id in [580788430070349823, 581113885512171519, 599405990164561918, 1248204388774707199, -1] {
    let own = id.word_shr(52).word_and(15)
    assert hierarchy.cell_to_parent(id, own) is Err(.Invalid)
    assert hierarchy.cell_to_children_size(id, own) is Err(.Invalid)
    assert hierarchy.cell_to_children(id, own) is Err(.Invalid)
    assert hierarchy.cell_to_center_child(id, own) is Err(.Invalid)
    assert hierarchy.cell_to_child_pos(id, own) is Err(.Invalid)
    assert hierarchy.child_pos_to_cell(-1, id, own) is Err(.Invalid)
  }
}

test child_lists_are_bounded {
  assert hierarchy.cell_to_children(PENTAGON_RES1, 9) is Err(.TooManyCells)
  assert hierarchy.cell_to_children(PENTAGON_RES1, 15) is Err(.TooManyCells)
}
