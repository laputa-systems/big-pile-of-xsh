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
