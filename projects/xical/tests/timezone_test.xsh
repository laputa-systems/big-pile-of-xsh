use timezone

pure synthetic_zone() -> timezone.Timezone {
  timezone.Timezone(
    -18000,
    [
      timezone.Transition(at: 1710054000, from_offset: -18000, to_offset: -14400),
      timezone.Transition(at: 1730613600, from_offset: -14400, to_offset: -18000),
    ],
  )
}

pure fixed_zone(offset: Int) -> timezone.Timezone {
  {initial_offset: offset, transitions: []}
}

pure dt(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> timezone.DateTime {
  {year: year, month: month, day: day, hour: hour, minute: minute, second: second}
}

pure int_result(value: Int) -> Result[Int, timezone.TimezoneError] {
  Ok(value)
}

pure dt_result(value: timezone.DateTime) -> Result[timezone.DateTime, timezone.TimezoneError] {
  Ok(value)
}

test offset_transitions {
  let zone = synthetic_zone()
  assert timezone.offset_at(zone, 1710053999) == int_result(-18000)
  assert timezone.offset_at(zone, 1710054000) == int_result(-14400)
  assert timezone.offset_at(zone, 1730613599) == int_result(-14400)
  assert timezone.offset_at(zone, 1730613600) == int_result(-18000)
  assert timezone.offset_at(zone, 1730613601) == int_result(-18000)
}

test convert_utc_to_local {
  let zone = synthetic_zone()
  assert timezone.to_local(zone, 1709969400) == dt_result(dt(2024, 3, 9, 2, 30, 0))
  assert timezone.to_local(zone, 1710055800) == dt_result(dt(2024, 3, 10, 3, 30, 0))
  assert timezone.to_local(zone, 1730611800) == dt_result(dt(2024, 11, 3, 1, 30, 0))
  assert timezone.to_local(zone, 1730615400) == dt_result(dt(2024, 11, 3, 1, 30, 0))
}

test gap_uses_offset_before_transition {
  let zone = synthetic_zone()
  let gap_start = dt(2024, 3, 10, 2, 0, 0)
  let gap_middle = dt(2024, 3, 10, 2, 30, 0)
  let shifted = dt(2024, 3, 10, 3, 30, 0)
  assert timezone.utc_from_local(zone, gap_start) == int_result(1710054000)
  assert timezone.utc_from_local(zone, gap_middle) == int_result(1710055800)
  assert timezone.utc_from_local(zone, shifted) == int_result(1710055800)
}

test fold_uses_first_occurrence {
  let zone = synthetic_zone()
  let ambiguous = dt(2024, 11, 3, 1, 30, 0)
  let fold_start = dt(2024, 11, 3, 1, 0, 0)
  let after_fold = dt(2024, 11, 3, 2, 0, 0)
  assert timezone.utc_from_local(zone, ambiguous) == int_result(1730611800)
  assert timezone.utc_from_local(zone, fold_start) == int_result(1730610000)
  assert timezone.utc_from_local(zone, after_fold) == int_result(1730617200)
}

test leap_and_civil_arithmetic {
  assert timezone.add_days(dt(2024, 2, 28, 9, 0, 0), 1) == dt_result(dt(2024, 2, 29, 9, 0, 0))
  assert timezone.add_days(dt(2024, 2, 28, 9, 0, 0), 2) == dt_result(dt(2024, 3, 1, 9, 0, 0))
  assert timezone.add_days(dt(2023, 2, 28, 9, 0, 0), 1) == dt_result(dt(2023, 3, 1, 9, 0, 0))
  assert timezone.add_days(dt(2000, 2, 28, 9, 0, 0), 1) == dt_result(dt(2000, 2, 29, 9, 0, 0))
  assert timezone.add_days(dt(2100, 2, 28, 9, 0, 0), 1) == dt_result(dt(2100, 3, 1, 9, 0, 0))
  assert timezone.weekday(dt(1970, 1, 1, 0, 0, 0)) == int_result(3)
  assert timezone.weekday(dt(2024, 1, 1, 0, 0, 0)) == int_result(0)
  assert timezone.weekday(dt(2024, 3, 10, 0, 0, 0)) == int_result(6)
  assert timezone.weekday(dt(1969, 12, 31, 0, 0, 0)) == int_result(2)
  assert timezone.utc_seconds(dt(1970, 1, 1, 0, 0, 0)) == int_result(0)
  assert timezone.utc_seconds(dt(2024, 2, 29, 12, 0, 0)) == int_result(1709208000)
  assert timezone.utc_seconds(dt(1, 1, 1, 0, 0, 0)) == int_result(timezone.MIN_UTC)
  assert timezone.utc_seconds(dt(9999, 12, 31, 23, 59, 59)) == int_result(timezone.MAX_UTC)
}

test reject_malformed_timezones {
  let unsorted = timezone.Timezone(
    -18000,
    [
      timezone.Transition(at: 1730613600, from_offset: -18000, to_offset: -14400),
      timezone.Transition(at: 1710054000, from_offset: -14400, to_offset: -18000),
    ],
  )
  assert timezone.validate(unsorted) is Err(.InvalidTransition)
  let mismatch = timezone.Timezone(
    -18000,
    [timezone.Transition(at: 1710054000, from_offset: -14400, to_offset: -18000)],
  )
  assert timezone.validate(mismatch) is Err(.InvalidTransition)
  let same_offset = timezone.Timezone(
    -18000,
    [timezone.Transition(at: 1710054000, from_offset: -18000, to_offset: -18000)],
  )
  assert timezone.validate(same_offset) is Err(.InvalidTransition)
  let outside = timezone.Timezone(
    -18000,
    [timezone.Transition(at: 253402300800, from_offset: -18000, to_offset: -14400)],
  )
  assert timezone.validate(outside) is Err(.InvalidTransition)
  let bad_offset = timezone.Timezone(86400, [])
  assert timezone.validate(bad_offset) is Err(.InvalidOffset)
  let many: List[timezone.Transition] = collect {
    for index in range(timezone.MAX_TRANSITIONS + 1) {
      let from = if index % 2 == 0 { -18000 } else { -14400 }
      let to = if index % 2 == 0 { -14400 } else { -18000 }
      yield timezone.Transition(
        at: 1710054000 + index * 86400,
        from_offset: from,
        to_offset: to,
      )
    }
  }
  let too_many = timezone.Timezone(-18000, many)
  assert timezone.validate(too_many) is Err(.TooManyTransitions)
}

test reject_invalid_dates_and_bounds {
  assert timezone.utc_seconds(dt(2023, 2, 29, 0, 0, 0)) is Err(.InvalidDateTime)
  assert timezone.utc_seconds(dt(2024, 13, 1, 0, 0, 0)) is Err(.InvalidDateTime)
  assert timezone.utc_seconds(dt(2024, 4, 31, 0, 0, 0)) is Err(.InvalidDateTime)
  assert timezone.utc_seconds(dt(2024, 1, 1, 24, 0, 0)) is Err(.InvalidDateTime)
  assert timezone.utc_seconds(dt(2024, 1, 1, 0, 60, 0)) is Err(.InvalidDateTime)
  assert timezone.utc_seconds(dt(2024, 1, 1, 0, 0, 60)) is Err(.InvalidDateTime)
  assert timezone.to_local(fixed_zone(0), timezone.MIN_UTC - 1) is Err(.OutOfRange)
  assert timezone.to_local(fixed_zone(0), timezone.MAX_UTC + 1) is Err(.OutOfRange)
  assert timezone.to_local(fixed_zone(-18000), timezone.MIN_UTC) is Err(.OutOfRange)
  assert timezone.to_local(fixed_zone(18000), timezone.MAX_UTC) is Err(.OutOfRange)
  assert timezone.utc_from_local(fixed_zone(18000), dt(1, 1, 1, 0, 0, 0)) is Err(.OutOfRange)
  assert timezone.utc_from_local(fixed_zone(-18000), dt(9999, 12, 31, 23, 59, 59)) is Err(.OutOfRange)
  assert timezone.add_days(dt(9999, 12, 31, 0, 0, 0), 1) is Err(.OutOfRange)
  assert timezone.add_days(dt(1, 1, 1, 0, 0, 0), -1) is Err(.OutOfRange)
  assert timezone.add_days(dt(2024, 1, 1, 0, 0, 0), 4000001) is Err(.OutOfRange)
  assert timezone.add_days(dt(2023, 2, 29, 0, 0, 0), 1) is Err(.InvalidDateTime)
}
