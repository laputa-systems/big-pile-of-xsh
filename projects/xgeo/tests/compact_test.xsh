use cell
use compact
use hierarchy

const PENTAGON_RES1 = 581109487465660415
const HEXAGON_RES7 = 612102521313296383

test sets_without_whole_families_match_reference {
  # Printed by reference/coverage.c from the pinned H3 library. One child is missing.
  let cells = [
    611298398963761151,
    611298399047647231,
    611298399014092799,
    611298399030870015,
    611298398980538367,
    611298398946983935,
  ]
  let kept = cells |> sort |> collect()
  assert (compact.compact_cells(cells) ?? []) == kept
}

test whole_families_become_one_cell_and_return {
  for parent in [PENTAGON_RES1, HEXAGON_RES7] {
    let finest = hierarchy.resolution_bits(parent) + 4
    let children = hierarchy.cell_to_children(parent, finest) ?? []
    assert (compact.compact_cells(children) ?? []) == [parent]
    assert (compact.uncompact_cells([parent], finest) ?? []) == children

    # Without the last child its siblings stay, one family at each level.
    let most = children[..children.len() - 1]
    let packed = compact.compact_cells(most) ?? []
    let siblings = 6 * 4 - (if parent == PENTAGON_RES1 { 1 } else { 0 })
    assert packed.len() == siblings
    let restored = compact.uncompact_cells(packed, finest) ?? [] |> sort |> collect()
    assert restored == most
  }
}

test empty_lists_are_allowed {
  assert (compact.compact_cells([]) ?? [1]).is_empty()
  assert (compact.uncompact_cells([], 3) ?? [1]).is_empty()
}

test invalid_sets_are_rejected {
  assert compact.compact_cells([PENTAGON_RES1, 0]) is Err(.Invalid)
  assert compact.compact_cells([PENTAGON_RES1, HEXAGON_RES7]) is Err(.ResolutionMismatch)
  assert compact.compact_cells([HEXAGON_RES7, HEXAGON_RES7]) is Err(.DuplicateCell)
  assert compact.uncompact_cells([0], 3) is Err(.Invalid)
  assert compact.uncompact_cells([HEXAGON_RES7], 6) is Err(.ResolutionMismatch)
  assert compact.uncompact_cells([HEXAGON_RES7], 16) is Err(.ResolutionMismatch)
  assert compact.uncompact_cells([PENTAGON_RES1], 15) is Err(.TooManyCells)
}
