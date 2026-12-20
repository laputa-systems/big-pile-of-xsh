##! Spherical coordinates and great-circle distance.

# Adapted from H3 latLng.c and constants.h, Copyright 2016-2023, 2026 Uber Technologies, Inc.
# Apache-2.0, see LICENSE-H3 and NOTICE-H3.

## A latitude/longitude coordinate in radians, matching H3's LatLng convention.
export type LatLng = {lat: Float, lng: Float}

## WGS84 authalic Earth radius in kilometers, as defined by H3.
export const EARTH_RADIUS_KM = 6371.007180918475

## Convert decimal degrees to radians.
export pure degs_to_rads(degs: Float) -> Float {
  degs * 0.0174532925199432957692369076848861271111
}

## Convert radians to decimal degrees.
export pure rads_to_degs(rads: Float) -> Float {
  rads * 57.29577951308232087679815481410517033240547
}

## Great-circle distance between two coordinates in radians.
export pure great_circle_distance_rads(a: LatLng, b: LatLng) -> Float {
  let sin_lat = ((b.lat - a.lat) * 0.5).sin()
  let sin_lng = ((b.lng - a.lng) * 0.5).sin()
  var hav = sin_lat * sin_lat + a.lat.cos() * b.lat.cos() * sin_lng * sin_lng
  if hav > 1.0 {
    hav = 1.0
  } else if hav < 0.0 {
    hav = 0.0
  }

  hav.sqrt().atan2((1.0 - hav).sqrt()) * 2.0
}

## Great-circle distance between two coordinates in kilometers.
export pure great_circle_distance_km(a: LatLng, b: LatLng) -> Float {
  great_circle_distance_rads(a:, b:) * EARTH_RADIUS_KM
}

## Great-circle distance between two coordinates in meters.
export pure great_circle_distance_m(a: LatLng, b: LatLng) -> Float {
  great_circle_distance_km(a:, b:) * 1000.0
}
