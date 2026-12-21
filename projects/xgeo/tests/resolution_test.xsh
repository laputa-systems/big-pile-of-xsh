use cell
use geo

const VECTORS = [
  {
    lat: 37.3615593,
    lng: -122.0553238,
    resolution: 1,
    id: 581672437419081727,
    clat: 0.70043058980431,
    clng: -2.1774855145343115,
  },
  {
    lat: 37.3615593,
    lng: -122.0553238,
    resolution: 5,
    id: 599686042433355775,
    clat: 0.6518070561696665,
    clng: -2.128889370371519,
  },
  {
    lat: 37.3615593,
    lng: -122.0553238,
    resolution: 10,
    id: 622204039724171263,
    clat: 0.6520810646348122,
    clng: -2.1302593756154167,
  },
  {
    lat: 37.3615593,
    lng: -122.0553238,
    resolution: 15,
    id: 644722037860998245,
    clat: 0.6520822904763934,
    clng: -2.1302672918621206,
  },
  {
    lat: 0.0,
    lng: 0.0,
    resolution: 1,
    id: 583031433791012863,
    clat: 0.036615395730990735,
    clng: 0.008717453336532618,
  },
  {
    lat: 0.0,
    lng: 0.0,
    resolution: 5,
    id: 601042424243945471,
    clat: 0.0011114967439768777,
    clng: -0.0002668802057978448,
  },
  {
    lat: 0.0,
    lng: 0.0,
    resolution: 10,
    id: 623560421467684863,
    clat: 0.0000031474087564316917,
    clng: -0.0000033136400102387557,
  },
  {
    lat: 0.0,
    lng: 0.0,
    resolution: 15,
    id: 646078419604526808,
    clat: 3.6251177948365416e-8,
    clng: 4.124613606215635e-8,
  },
  {
    lat: 90.0,
    lng: 0.0,
    resolution: 1,
    id: 581021526535438335,
    clat: 1.5165145802366145,
    clng: -1.9300694488639631,
  },
  {
    lat: 90.0,
    lng: 0.0,
    resolution: 5,
    id: 599034148002201599,
    clat: 1.5700737047763798,
    clng: -0.8795925594873027,
  },
  {
    lat: 90.0,
    lng: 0.0,
    resolution: 10,
    id: 621552145932189695,
    clat: 1.5707939106636817,
    clng: 1.6821685011448282,
  },
  {
    lat: 90.0,
    lng: 0.0,
    resolution: 15,
    id: 644070144069010329,
    clat: 1.5707962554604582,
    clng: -0.6314356718475008,
  },
  {
    lat: -90.0,
    lng: 0.0,
    resolution: 1,
    id: 585234855093075967,
    clat: -1.5168940682186616,
    clng: -2.4240389553819846,
  },
  {
    lat: -90.0,
    lng: 0.0,
    resolution: 5,
    id: 603246196659585023,
    clat: -1.57007370477638,
    clng: 2.2620000941027314,
  },
  {
    lat: -90.0,
    lng: 0.0,
    resolution: 10,
    id: 625764193958461439,
    clat: -1.5707939106636817,
    clng: -1.4594241524449652,
  },
  {
    lat: -90.0,
    lng: 0.0,
    resolution: 15,
    id: 648282192095284420,
    clat: -1.5707962322217686,
    clng: -3.0303344821489824,
  },
  {
    lat: 51.5072,
    lng: -0.1276,
    resolution: 1,
    id: 581412952674926591,
    clat: 0.9364182584881634,
    clng: 0.0037395233642639894,
  },
  {
    lat: 51.5072,
    lng: -0.1276,
    resolution: 5,
    id: 599423697240981503,
    clat: 0.8981184354526848,
    clng: -0.000840547285968359,
  },
  {
    lat: 51.5072,
    lng: -0.1276,
    resolution: 10,
    id: 621942988325912575,
    clat: 0.8989672921279893,
    clng: -0.0022138217849674096,
  },
  {
    lat: 51.5072,
    lng: -0.1276,
    resolution: 15,
    id: 644460986462743977,
    clat: 0.8989701835558358,
    clng: -0.0022271328899342085,
  },
  {
    lat: -33.8688,
    lng: 151.2093,
    resolution: 1,
    id: 584311265325744127,
    clat: -0.6001915955381868,
    clng: 2.6909887441200375,
  },
  {
    lat: -33.8688,
    lng: 151.2093,
    resolution: 5,
    id: 602322242893774847,
    clat: -0.591694300876622,
    clng: 2.6393476580252218,
  },
  {
    lat: -33.8688,
    lng: 151.2093,
    resolution: 10,
    id: 624840240438902783,
    clat: -0.5911147011334418,
    clng: 2.639103097960575,
  },
  {
    lat: -33.8688,
    lng: 151.2093,
    resolution: 15,
    id: 647358238575743144,
    clat: -0.5911220710280708,
    clng: 2.639100040589031,
  },
  {
    lat: 0.0,
    lng: 179.9999,
    resolution: 1,
    id: 583194161511923711,
    clat: 0.03556117285435878,
    clng: 3.115768864613515,
  },
  {
    lat: 0.0,
    lng: 179.9999,
    resolution: 5,
    id: 601207835245674495,
    clat: 0.0007159288191391367,
    clng: 3.141345795470601,
  },
  {
    lat: 0.0,
    lng: 179.9999,
    resolution: 10,
    id: 623725832880947199,
    clat: -0.0000031474087566259808,
    clng: 3.141589339949783,
  },
  {
    lat: 0.0,
    lng: 179.9999,
    resolution: 15,
    id: 646243831017777987,
    clat: 1.0653188053932894e-9,
    clng: 3.141590840893885,
  },
  {
    lat: 0.0,
    lng: -179.9999,
    resolution: 1,
    id: 583194161511923711,
    clat: 0.03556117285435878,
    clng: 3.115768864613515,
  },
  {
    lat: 0.0,
    lng: -179.9999,
    resolution: 5,
    id: 601207835245674495,
    clat: 0.0007159288191391367,
    clng: 3.141345795470601,
  },
  {
    lat: 0.0,
    lng: -179.9999,
    resolution: 10,
    id: 623725832880947199,
    clat: -0.0000031474087566259808,
    clng: 3.141589339949783,
  },
  {
    lat: 0.0,
    lng: -179.9999,
    resolution: 15,
    id: 646243831017778285,
    clat: -2.670254525827254e-8,
    clng: -3.1415908872549427,
  },
  {
    lat: -54.0,
    lng: -67.5,
    resolution: 1,
    id: 584896205511720959,
    clat: -0.9587446376166274,
    clng: -1.1552983508127395,
  },
  {
    lat: -54.0,
    lng: -67.5,
    resolution: 5,
    id: 602906323012550655,
    clat: -0.9413660824784709,
    clng: -1.1785567244847932,
  },
  {
    lat: -54.0,
    lng: -67.5,
    resolution: 10,
    id: 625424320928448511,
    clat: -0.9424796536501506,
    clng: -1.1780835393152165,
  },
  {
    lat: -54.0,
    lng: -67.5,
    resolution: 15,
    id: 647942319065288802,
    clat: -0.9424777535672688,
    clng: -1.1780972928470708,
  },
  {
    lat: 19.4,
    lng: -155.3,
    resolution: 1,
    id: 582604823279435775,
    clat: 0.37150710994321545,
    clng: -2.6648296904401727,
  },
  {
    lat: 19.4,
    lng: -155.3,
    resolution: 5,
    id: 600616165919686655,
    clat: 0.3373469060647543,
    clng: -2.709467250541375,
  },
  {
    lat: 19.4,
    lng: -155.3,
    resolution: 10,
    id: 623134163864780799,
    clat: 0.3385966262255746,
    clng: -2.7104892804206666,
  },
  {
    lat: 19.4,
    lng: -155.3,
    resolution: 15,
    id: 645652162001610917,
    clat: 0.33859382413883327,
    clng: -2.710496302959683,
  },
]

const PENTAGON_CENTERS = [
  {resolution: 1, id: 581109487465660415, clat: 1.129228028273216, clng: 0.18389136451249344},
  {resolution: 1, id: 582692784209657855, clat: 0.1823405716144519, clng: 1.0150434523068748},
  {resolution: 1, id: 583889052860678143, clat: -0.41395588772480996, clng: 1.9699125239720898},
  {resolution: 2, id: 585609238802333695, clat: 1.129228028273216, clng: 0.18389136451249344},
  {resolution: 2, id: 587192535546331135, clat: 0.1823405716144519, clng: 1.0150434523068748},
  {resolution: 2, id: 588388804197351423, clat: -0.41395588772480996, clng: 1.9699125239720898},
  {resolution: 5, id: 599119489002373119, clat: 1.129228028273216, clng: 0.1838913645124929},
  {resolution: 5, id: 600702785746370559, clat: 0.18234057161445208, clng: 1.0150434523068748},
  {resolution: 5, id: 601899054397390847, clat: -0.41395588772481, clng: 1.9699125239720898},
  {resolution: 15, id: 644155484202336256, clat: 1.129228028273216, clng: 0.18389136451249252},
  {resolution: 15, id: 645738780946333696, clat: 0.18234057161445225, clng: 1.0150434523068745},
  {resolution: 15, id: 646935049597353984, clat: -0.4139558877248102, clng: 1.96991252397209},
]

const PENTAGON_BASES = [4, 14, 24, 38, 49, 58, 63, 72, 83, 97, 107, 117]

pure cell_at(g: geo.LatLng, resolution: Int) -> Int {
  cell.lat_lng_to_cell(g, resolution) ?? -1
}

pure close(a: Float, b: Float) -> Bool {
  (a - b).abs() <= 1e-12
}

test lat_lng_to_cell_matches_reference_across_resolutions {
  for row in VECTORS {
    let g = geo.LatLng(lat: geo.degs_to_rads(row.lat), lng: geo.degs_to_rads(row.lng))
    assert cell_at(g, row.resolution) == row.id, f"{row.lat} {row.lng} at {row.resolution}"
  }
}

test cell_to_lat_lng_matches_reference_across_resolutions {
  for row in VECTORS {
    if let Ok(center) = cell.cell_to_lat_lng(row.id) {
      assert close(center.lat, row.clat), f"latitude of {row.id}"
      assert close(center.lng, row.clng), f"longitude of {row.id}"
      assert cell_at(center, row.resolution) == row.id
    } else {
      assert false, f"{row.id} has no center"
    }
  }
}

test pentagon_centers_match_reference {
  for row in PENTAGON_CENTERS {
    if let Ok(center) = cell.cell_to_lat_lng(row.id) {
      assert close(center.lat, row.clat), f"latitude of {row.id}"
      assert close(center.lng, row.clng), f"longitude of {row.id}"
      assert cell_at(center, row.resolution) == row.id
    } else {
      assert false, f"{row.id} has no center"
    }
  }
}

test every_pentagon_center_roundtrips_at_every_resolution {
  for base in PENTAGON_BASES {
    for resolution in range(16) {
      let digits = collect {
        for _ in range(resolution) {
          yield 0
        }
      }
      if let Ok(id) = cell.encode(cell.Cell(resolution:, base:, digits:)) {
        if let Ok(center) = cell.cell_to_lat_lng(id) {
          assert cell_at(center, resolution) == id, f"pentagon {base} at {resolution}"
        } else {
          assert false
        }
      } else {
        assert false
      }
    }
  }
}

test every_cell_through_resolution_two_roundtrips {
  for base in range(122) {
    for first in range(7) {
      for second in range(7) {
        if let Ok(id) = cell.encode(cell.Cell(resolution: 2, base:, digits: [first, second])) {
          if let Ok(center) = cell.cell_to_lat_lng(id) {
            assert cell_at(center, 2) == id, f"{base} {first} {second}"
          } else {
            assert false
          }
        }
      }
    }
  }
}

test pentagon_descendants_through_resolution_three_roundtrip {
  for base in PENTAGON_BASES {
    for first in range(7) {
      for second in range(7) {
        for third in range(7) {
          if let Ok(id) = cell.encode(cell.Cell(resolution: 3, base:, digits: [first, second, third])) {
            if let Ok(center) = cell.cell_to_lat_lng(id) {
              assert cell_at(center, 3) == id, f"{base} {first} {second} {third}"
            } else {
              assert false
            }
          }
        }
      }
    }
  }
}
