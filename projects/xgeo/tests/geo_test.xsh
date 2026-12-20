use cell
use geo

test degree_radian_conversion {
  let half_turn = geo.degs_to_rads(180.0)
  assert (half_turn - 3.141592653589793).abs() < 1e-15
  assert (geo.rads_to_degs(half_turn) - 180.0).abs() < 1e-12
  assert geo.degs_to_rads(0.0) == 0.0
}

test great_circle_distance_reference_pairs {
  let cases = [
    {
      lat1: 0.0,
      lng1: 0.0,
      lat2: 0.0,
      lng2: 0.0,
      rads: 0.0,
      km: 0.0,
      m: 0.0,
    },
    {
      lat1: 0.0,
      lng1: 0.0,
      lat2: 0.0,
      lng2: 90.0,
      rads: 1.5707963267948963,
      km: 10007.554677770648,
      m: 10007554.677770648,
    },
    {
      lat1: 90.0,
      lng1: 0.0,
      lat2: 0.0,
      lng2: 0.0,
      rads: 1.5707963267948963,
      km: 10007.554677770648,
      m: 10007554.677770648,
    },
    {
      lat1: 90.0,
      lng1: 0.0,
      lat2: -90.0,
      lng2: 0.0,
      rads: 3.1415926535897931,
      km: 20015.109355541299,
      m: 20015109.3555413,
    },
    {
      lat1: 0.0,
      lng1: 179.999,
      lat2: 0.0,
      lng2: -179.999,
      rads: 3.4906585040484618e-05,
      km: 0.22239010395426892,
      m: 222.39010395426891,
    },
    {
      lat1: 45.0,
      lng1: 45.0,
      lat2: -45.0,
      lng2: -135.0,
      rads: 3.1415926535897931,
      km: 20015.109355541299,
      m: 20015109.3555413,
    },
    {
      lat1: 70.0,
      lng1: -90.0,
      lat2: -70.0,
      lng2: 90.0,
      rads: 3.1415926325163688,
      km: 20015.109221282361,
      m: 20015109.221282359,
    },
    {
      lat1: 60.0,
      lng1: 179.999,
      lat2: -60.0,
      lng2: -179.999,
      rads: 2.0943951025690661,
      km: 13343.406238148005,
      m: 13343406.238148006,
    },
    {
      lat1: 30.0,
      lng1: 120.0,
      lat2: -30.0,
      lng2: -120.0,
      rads: 2.2459278597319288,
      km: 14308.822522176979,
      m: 14308822.522176979,
    },
    {
      lat1: 10.0,
      lng1: -170.0,
      lat2: -80.0,
      lng2: 170.0,
      rads: 1.5811096788654693,
      km: 10073.261117871609,
      m: 10073261.117871609,
    },
  ]
  for c in cases {
    let a = geo.LatLng(lat: geo.degs_to_rads(c.lat1), lng: geo.degs_to_rads(c.lng1))
    let b = geo.LatLng(lat: geo.degs_to_rads(c.lat2), lng: geo.degs_to_rads(c.lng2))
    assert (geo.great_circle_distance_rads(a:, b:) - c.rads).abs() < 1e-12
    assert (geo.great_circle_distance_km(a:, b:) - c.km).abs() < 1e-9
    assert (geo.great_circle_distance_m(a:, b:) - c.m).abs() < 1e-6
  }
}

test resolution_zero_synthetic_points {
  let cases = [
    {lat: 90.0, lng: 0.0, id: 576495936675512319},
    {lat: 90.0, lng: 179.999, id: 576495936675512319},
    {lat: -90.0, lng: 0.0, id: 580753245698260991},
    {lat: -90.0, lng: -179.999, id: 580753245698260991},
    {lat: 0.0, lng: 0.0, id: 578536630256664575},
    {lat: 0.0, lng: 90.0, id: 578853289605464063},
    {lat: 0.0, lng: -90.0, id: 578395892768309247},
    {lat: 0.0, lng: 179.999, id: 578712552117108735},
    {lat: 0.0, lng: -179.999, id: 578712552117108735},
    {lat: 45.0, lng: 45.0, id: 577269992861466623},
    {lat: 45.0, lng: -135.0, id: 577199624117288959},
    {lat: -45.0, lng: 45.0, id: 580049558256484351},
    {lat: -45.0, lng: -135.0, id: 579979189512306687},
    {lat: 70.0, lng: -90.0, id: 576742227280134143},
    {lat: -70.0, lng: 90.0, id: 580506955093639167},
    {lat: 60.0, lng: 179.999, id: 576882964768489471},
    {lat: -60.0, lng: -179.999, id: 580612508209905663},
    {lat: 30.0, lng: 120.0, id: 577621836582354943},
    {lat: -30.0, lng: -120.0, id: 579592161419329535},
    {lat: 10.0, lng: -170.0, id: 578466261512486911},
  ]
  for c in cases {
    let g = geo.LatLng(lat: geo.degs_to_rads(c.lat), lng: geo.degs_to_rads(c.lng))
    if let Ok(id) = cell.lat_lng_to_cell(g, 0) {
      assert id == c.id
      if let Ok(decoded) = cell.decode(id) {
        assert decoded.resolution == 0
        assert decoded.digits == []
      } else {
        assert false
      }
    } else {
      assert false
    }
  }
}

test resolution_zero_cell_centers_reference_tolerances {
  let cases = [
    {base: 0, id: 576495936675512319, lat: 1.3830407611727431, lng: 0.66363364511495881},
    {base: 4, id: 576636674163867647, lat: 1.1292280282732159, lng: 0.18389136451249349},
    {base: 16, id: 577058886628933631, lat: 0.80358264971898985, lng: 1.2483974196173961},
    {base: 49, id: 578219970907865087, lat: 0.1823405716144518, lng: 1.0150434523068748},
    {base: 58, id: 578536630256664575, lat: 0.040157968548126428, lng: -0.091549331230926803},
    {base: 97, id: 579908820768129023, lat: -0.68242373812277446, lng: -1.0070549712835017},
    {base: 117, id: 580612508209905663, lat: -1.1292280282732161, lng: -2.9577012890773009},
    {base: 121, id: 580753245698260991, lat: -1.3830407611727431, lng: -2.4779590084748349},
  ]
  for c in cases {
    if let Ok(id) = cell.encode(cell.Cell(resolution: 0, base: c.base, digits: [])) {
      assert id == c.id
      if let Ok(center) = cell.cell_to_lat_lng(id) {
        assert (center.lat - c.lat).abs() < 1e-12
        assert (center.lng - c.lng).abs() < 1e-12
      } else {
        assert false
      }
    } else {
      assert false
    }
  }
}

test resolution_zero_cell_centers_roundtrip_all_base_cells {
  for base in range(122) {
    if let Ok(id) = cell.encode(cell.Cell(resolution: 0, base:, digits: [])) {
      if let Ok(center) = cell.cell_to_lat_lng(id) {
        if let Ok(back) = cell.lat_lng_to_cell(center, 0) {
          assert back == id
        } else {
          assert false
        }
      } else {
        assert false
      }
    } else {
      assert false
    }
  }
}

test reject_cell_centers_outside_resolution_zero {
  for id in [0, -1, 599405990164561918, 599405996607012863, 580788430070349823, 581113885512171519] {
    assert cell.cell_to_lat_lng(id) is Err(.Invalid)
  }

  for resolution in range(1, 16) {
    let digits = collect {
      for _ in range(resolution) {
        yield 0
      }
    }
    if let Ok(id) = cell.encode(cell.Cell(resolution:, base: 0, digits:)) {
      assert cell.cell_to_lat_lng(id) is Err(.UnsupportedResolution)
    } else {
      assert false
    }
  }

  assert cell.cell_to_lat_lng(599405990164561919) is Err(.UnsupportedResolution)
  assert cell.cell_to_lat_lng(581109487465660415) is Err(.UnsupportedResolution)
}

test reject_unsupported_resolution {
  let g = geo.LatLng(lat: 0.0, lng: 0.0)
  for resolution in [-1, 1, 2, 15, 16] {
    assert cell.lat_lng_to_cell(g, resolution) is Err(.UnsupportedResolution)
  }

  assert cell.lat_lng_to_cell(g, 0) is Ok(578536630256664575)
}

test reject_nonfinite_coordinates {
  let nan = 0.0 / 0.0
  let inf = 1.0 / 0.0
  assert cell.lat_lng_to_cell(geo.LatLng(lat: nan, lng: 0.0), 0) is Err(.InvalidLatLng)
  assert cell.lat_lng_to_cell(geo.LatLng(lat: 0.0, lng: inf), 0) is Err(.InvalidLatLng)
}

test projection_rounds_at_face_radius_boundary {
  for latitude in [54.06447398110965, 54.06447398110966] {
    let g = geo.LatLng(lat: geo.degs_to_rads(latitude), lng: geo.degs_to_rads(60.17832409518123))
    assert cell.lat_lng_to_cell(g, 0) is Ok(577058886628933631)
  }
}
