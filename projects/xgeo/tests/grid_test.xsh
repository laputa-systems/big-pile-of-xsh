use cell
use grid

# Rings printed by reference/grid.c from the pinned H3 library, each sorted by ID: around the
# base cell 4 pentagon at resolutions 1 and 15 and around a hexagon at resolution 10.
const DISKS = [
  {
    id: 581109487465660415,
    rings: [
      [
        581109487465660415,
      ],
      [
        581118283558682623,
        581122681605193727,
        581127079651704831,
        581131477698215935,
        581135875744727039,
      ],
      [
        580986342163349503,
        580990740209860607,
        581091895279615999,
        581096293326127103,
        581267817140060159,
        581272215186571263,
        581408554628415487,
        581412952674926591,
        581514107744681983,
        581518505791193087,
      ],
    ],
  },
  {
    id: 644155484202336256,
    rings: [
      [
        644155484202336256,
      ],
      [
        644155484202336258,
        644155484202336259,
        644155484202336260,
        644155484202336261,
        644155484202336262,
      ],
      [
        644155484202336273,
        644155484202336277,
        644155484202336284,
        644155484202336285,
        644155484202336290,
        644155484202336291,
        644155484202336298,
        644155484202336302,
        644155484202336305,
        644155484202336307,
      ],
    ],
  },
  {
    id: 622201774541012991,
    rings: [
      [
        622201774541012991,
      ],
      [
        622201774540881919,
        622201774541045759,
        622201774541078527,
        622201774541963263,
        622201774542028799,
        622201774542258175,
      ],
      [
        622201774540914687,
        622201774540947455,
        622201774540980223,
        622201774541340671,
        622201774541930495,
        622201774541996031,
        622201774542094335,
        622201774542192639,
        622201774542290943,
        622201774542389247,
        622201774542487551,
        622201774542618623,
      ],
    ],
  },
]

const PENTAGON = 581109487465660415

pure sorted(cells: List[Int]) -> List[Int] {
  cells |> sort |> collect()
}

test disks_match_reference {
  for row in DISKS {
    if let Ok(rings) = grid.grid_rings(row.id, 2) {
      assert [sorted(ring) for ring in rings] == row.rings, f"rings of {row.id}"
    } else {
      assert false
    }

    if let Ok(cells) = grid.neighbors(row.id) {
      assert sorted(cells) == row.rings[1], f"neighbors of {row.id}"
    } else {
      assert false
    }
  }
}

test disk_and_ring_agree_with_the_rings {
  if let Ok(rings) = grid.grid_rings(PENTAGON, 4) {
    if let Ok(cells) = grid.grid_disk(PENTAGON, 4) {
      assert cells == [found for ring in rings for found in ring]
    } else {
      assert false
    }

    for k in range(5) {
      if let Ok(ring) = grid.grid_ring(PENTAGON, k) {
        assert ring == rings[k]
      } else {
        assert false
      }
    }
  } else {
    assert false
  }
}

test ring_sizes_on_a_whole_globe_match_reference {
  # At resolution 1 gridRing lists cells twice for the last ring, gridDiskDistances does not.
  for row in [
    {id: 576495936675512319, sizes: [1, 6, 11, 16, 19, 20, 19, 16, 11, 3, 0, 0, 0]},
    {id: 581118283558682623, sizes: [1, 6, 11, 16, 21, 26, 31, 36, 41, 46, 49, 50, 50]},
  ] {
    if let Ok(rings) = grid.grid_rings(row.id, 12) {
      assert [ring.len() for ring in rings] == row.sizes, f"{row.id}"
    } else {
      assert false
    }
  }
}

test neighbors_are_mutual_around_every_base_cell {
  for base in range(122) {
    if let Ok(id) = cell.encode(cell.Cell(resolution: 0, base:, digits: [])) {
      if let Ok(cells) = grid.neighbors(id) {
        if cell.is_pentagon(id) {
          assert cells.len() == 5
        } else {
          assert cells.len() == 6
        }

        for found in cells {
          assert grid.are_neighbors(found, id) is Ok(true)
        }
      } else {
        assert false
      }
    } else {
      assert false
    }
  }
}

test neighbor_answers_match_reference {
  assert grid.are_neighbors(PENTAGON, 581122681605193727) is Ok(true)
  assert grid.are_neighbors(PENTAGON, 581096293326127103) is Ok(false)
  assert grid.are_neighbors(PENTAGON, PENTAGON) is Ok(false)
  assert grid.are_neighbors(PENTAGON, 576495936675512319) is Err(.ResolutionMismatch)
}

test invalid_arguments_are_rejected {
  for id in [0, -1, 580788430070349823, 581113885512171519, 599405990164561918] {
    assert grid.neighbors(id) is Err(.Invalid)
    assert grid.grid_rings(id, 1) is Err(.Invalid)
    assert grid.grid_disk(id, 1) is Err(.Invalid)
    assert grid.grid_ring(id, 1) is Err(.Invalid)
    assert grid.are_neighbors(id, PENTAGON) is Err(.Invalid)
    assert grid.are_neighbors(PENTAGON, id) is Err(.Invalid)
    assert grid.grid_rings(id, -1) is Err(.InvalidDistance)
  }

  assert grid.grid_disk(PENTAGON, -1) is Err(.InvalidDistance)
  assert grid.grid_disk(PENTAGON, 577) is Err(.TooManyCells)
  assert grid.grid_ring(PENTAGON, 9223372036854775807) is Err(.TooManyCells)
}
