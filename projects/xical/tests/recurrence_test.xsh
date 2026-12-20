use recurrence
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

pure daily(interval: Int, count: Int, by_days: List[Int]) -> recurrence.Rule {
  recurrence.Rule(frequency: recurrence.Daily, interval:, count:, by_days:)
}

pure weekly(interval: Int, count: Int, by_days: List[Int]) -> recurrence.Rule {
  recurrence.Rule(frequency: recurrence.Weekly, interval:, count:, by_days:)
}

pure monthly(interval: Int, count: Int) -> recurrence.Rule {
  recurrence.Rule(frequency: recurrence.Monthly, interval:, count:, by_days: [])
}

pure local_key(local: timezone.DateTime) -> Int {
  local.year * 10000000000
    + local.month * 100000000
    + local.day * 1000000
    + local.hour * 10000
    + local.minute * 100
    + local.second
}

pure utc_list(result: Result[List[recurrence.Occurrence], recurrence.RecurrenceError]) -> List[Int] {
  if let Ok(items) = result {
    [item.utc for item in items]
  } else {
    []
  }
}

pure local_list(result: Result[List[recurrence.Occurrence], recurrence.RecurrenceError]) -> List[Int] {
  if let Ok(items) = result {
    [local_key(item.local) for item in items]
  } else {
    []
  }
}

test parse_daily_rule {
  let expected: Result[recurrence.Rule, recurrence.RecurrenceError] = Ok(
    recurrence.Rule(frequency: recurrence.Daily, interval: 1, count: 3, by_days: []),
  )
  assert recurrence.parse_rule("FREQ=DAILY;COUNT=3") == expected
  let stepped: Result[recurrence.Rule, recurrence.RecurrenceError] = Ok(
    recurrence.Rule(frequency: recurrence.Daily, interval: 3, count: 2, by_days: []),
  )
  assert recurrence.parse_rule("FREQ=DAILY;INTERVAL=3;COUNT=2") == stepped
}

test parse_weekly_rule_is_case_insensitive_and_sorted {
  let expected: Result[recurrence.Rule, recurrence.RecurrenceError] = Ok(
    recurrence.Rule(frequency: recurrence.Weekly, interval: 1, count: 3, by_days: [0, 6]),
  )
  assert recurrence.parse_rule("freq=weekly;byday=su,mo;count=3;wkst=mo") == expected
}

test parse_monthly_rule {
  let expected: Result[recurrence.Rule, recurrence.RecurrenceError] = Ok(
    recurrence.Rule(frequency: recurrence.Monthly, interval: 1, count: 3, by_days: []),
  )
  assert recurrence.parse_rule("FREQ=MONTHLY;COUNT=3") == expected
  let stepped: Result[recurrence.Rule, recurrence.RecurrenceError] = Ok(
    recurrence.Rule(frequency: recurrence.Monthly, interval: 2, count: 4, by_days: []),
  )
  assert recurrence.parse_rule("freq=monthly;interval=2;count=4;wkst=mo") == stepped
}

test reject_malformed_rules {
  let invalid = [
    "",
    "COUNT=3",
    "FREQ=DAILY;",
    "FREQ=DAILY;COUNT=3;;INTERVAL=1",
    "=DAILY;COUNT=3",
    "FREQ=DAILY;COUNT=3;=1",
    "FREQ=DAILY;COUNT=3;BYDAY=",
    "FREQ=DAILY;COUNT=3;BYDAY=MO,MO",
    "FREQ=DAILY;COUNT=3;BYDAY=XX",
    "FREQ=DAILY;COUNT=3;BYDAY=MON",
    "FREQ=DAILY;COUNT=03",
    "FREQ=DAILY;COUNT=abc",
    "FREQ=DAILY;COUNT=-1",
    "FREQ=DAILY;COUNT=3;INTERVAL=abc",
    "FREQ=DAILY;COUNT=3;FREQ=WEEKLY",
    "FREQ=DAILY;COUNT=3;COUNT=4",
    "FREQ=DAILY;COUNT=3;BYDAY=MO;BYDAY=TU",
  ]
  for input in invalid {
    assert recurrence.parse_rule(input) is Err(.InvalidRule)
  }

  let missing_count = ["FREQ=DAILY", "FREQ=WEEKLY;INTERVAL=2", "FREQ=MONTHLY;INTERVAL=2"]
  for input in missing_count {
    assert recurrence.parse_rule(input) is Err(.MissingCount)
  }

  let unsupported = [
    "FREQ=YEARLY;COUNT=3",
    "FREQ=HOURLY;COUNT=3",
    "FREQ=MONTHLY;BYDAY=MO;COUNT=3",
    "FREQ=MONTHLY;BYDAY=MO",
    "FREQ=DAILY;COUNT=3;UNTIL=20250101T000000Z",
    "FREQ=MONTHLY;COUNT=3;UNTIL=20250101T000000Z",
    "FREQ=DAILY;COUNT=3;BYMONTH=1",
    "FREQ=MONTHLY;COUNT=3;BYMONTH=1",
    "FREQ=DAILY;COUNT=3;WKST=SU",
    "FREQ=DAILY;COUNT=3;X-FOO=1",
  ]
  for input in unsupported {
    assert recurrence.parse_rule(input) is Err(.UnsupportedRule)
  }

  let bad_count = [
    "FREQ=DAILY;COUNT=0",
    "FREQ=DAILY;COUNT=1025",
    "FREQ=MONTHLY;COUNT=0",
    "FREQ=MONTHLY;COUNT=1025",
  ]
  for input in bad_count {
    assert recurrence.parse_rule(input) is Err(.InvalidCount)
  }

  let bad_interval = [
    "FREQ=DAILY;INTERVAL=0;COUNT=3",
    "FREQ=DAILY;INTERVAL=1025;COUNT=3",
    "FREQ=MONTHLY;INTERVAL=0;COUNT=3",
    "FREQ=MONTHLY;INTERVAL=1025;COUNT=3",
  ]
  for input in bad_interval {
    assert recurrence.parse_rule(input) is Err(.InvalidInterval)
  }

  var long = "FREQ=DAILY;COUNT=3"
  while long.byte_len() <= recurrence.MAX_RULE_LENGTH {
    long = long + long
  }

  assert recurrence.parse_rule(long) is Err(.TooLarge)
}

test expand_daily_across_spring_gap {
  let result = recurrence.expand(daily(1, 4, []), dt(2024, 3, 9, 2, 30, 0), synthetic_zone())
  assert utc_list(result) == [1709969400, 1710055800, 1710138600, 1710225000]
  assert local_list(result) == [
    20240309023000,
    20240310023000,
    20240311023000,
    20240312023000,
  ]
}

test expand_daily_across_fall_fold {
  let result = recurrence.expand(daily(1, 4, []), dt(2024, 11, 2, 1, 30, 0), synthetic_zone())
  assert utc_list(result) == [1730525400, 1730611800, 1730701800, 1730788200]
  assert local_list(result) == [
    20241102013000,
    20241103013000,
    20241104013000,
    20241105013000,
  ]
}

test expand_weekly_interval_and_byday_across_gap {
  let parsed = recurrence.parse_rule("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,SU;COUNT=5")
  if let Ok(rule) = parsed {
    let result = recurrence.expand(rule, dt(2024, 3, 4, 2, 30, 0), synthetic_zone())
    assert utc_list(result) == [1709537400, 1710055800, 1710743400, 1711261800, 1711953000]
    assert local_list(result) == [
      20240304023000,
      20240310023000,
      20240318023000,
      20240324023000,
      20240401023000,
    ]
  } else {
    assert false
  }
}

test expand_daily_byday_filter_across_gap {
  let result = recurrence.expand(daily(1, 4, [0, 2]), dt(2024, 3, 4, 9, 0, 0), synthetic_zone())
  assert utc_list(result) == [1709560800, 1709733600, 1710162000, 1710334800]
  assert local_list(result) == [
    20240304090000,
    20240306090000,
    20240311090000,
    20240313090000,
  ]
  let stepped = recurrence.expand(daily(2, 4, [0, 2]), dt(2024, 3, 4, 9, 0, 0), synthetic_zone())
  assert utc_list(stepped) == [1709560800, 1709733600, 1710766800, 1710939600]
  assert local_list(stepped) == [
    20240304090000,
    20240306090000,
    20240318090000,
    20240320090000,
  ]
}

test expand_daily_interval_and_leap_days {
  let leap_2024 = recurrence.expand(daily(1, 4, []), dt(2024, 2, 28, 12, 0, 0), fixed_zone(-18000))
  assert utc_list(leap_2024) == [1709139600, 1709226000, 1709312400, 1709398800]
  assert local_list(leap_2024) == [
    20240228120000,
    20240229120000,
    20240301120000,
    20240302120000,
  ]
  let nonleap_2023 = recurrence.expand(daily(1, 3, []), dt(2023, 2, 28, 12, 0, 0), fixed_zone(-18000))
  assert utc_list(nonleap_2023) == [1677603600, 1677690000, 1677776400]
  assert local_list(nonleap_2023) == [20230228120000, 20230301120000, 20230302120000]
  let leap_2000 = recurrence.expand(daily(1, 3, []), dt(2000, 2, 28, 12, 0, 0), fixed_zone(0))
  assert utc_list(leap_2000) == [951739200, 951825600, 951912000]
  assert local_list(leap_2000) == [20000228120000, 20000229120000, 20000301120000]
  let nonleap_2100 = recurrence.expand(daily(1, 3, []), dt(2100, 2, 28, 12, 0, 0), fixed_zone(0))
  assert utc_list(nonleap_2100) == [4107499200, 4107585600, 4107672000]
  assert local_list(nonleap_2100) == [21000228120000, 21000301120000, 21000302120000]
}

test expand_interval_steps_and_weekly_leap_day {
  let stepped = recurrence.expand(daily(3, 3, []), dt(2024, 1, 1, 0, 0, 0), synthetic_zone())
  assert utc_list(stepped) == [1704085200, 1704344400, 1704603600]
  assert local_list(stepped) == [20240101000000, 20240104000000, 20240107000000]
  let weekly_plain = recurrence.expand(weekly(2, 3, []), dt(2024, 3, 4, 2, 30, 0), synthetic_zone())
  assert utc_list(weekly_plain) == [1709537400, 1710743400, 1711953000]
  assert local_list(weekly_plain) == [20240304023000, 20240318023000, 20240401023000]
  let weekly_leap = recurrence.expand(weekly(1, 3, [3]), dt(2024, 2, 22, 9, 0, 0), fixed_zone(-18000))
  assert utc_list(weekly_leap) == [1708610400, 1709215200, 1709820000]
  assert local_list(weekly_leap) == [20240222090000, 20240229090000, 20240307090000]
}

pure error_result(
  error: recurrence.RecurrenceError,
) -> Result[List[recurrence.Occurrence], recurrence.RecurrenceError] {
  Err(error)
}

test accept_maximum_bounded_count {
  let parsed = recurrence.parse_rule("FREQ=DAILY;COUNT=1024")
  assert parsed is Ok(_)
  let result = recurrence.expand(daily(1, recurrence.MAX_COUNT, []), dt(2024, 1, 1, 0, 0, 0), fixed_zone(0))
  let values = utc_list(result)
  assert values.len() == recurrence.MAX_COUNT
  let monthly_result = recurrence.expand(
    monthly(1, recurrence.MAX_COUNT),
    dt(2024, 1, 31, 0, 0, 0),
    fixed_zone(0),
  )
  assert utc_list(monthly_result).len() == recurrence.MAX_COUNT
}

test expand_monthly_skips_impossible_dates {
  let zone = synthetic_zone()
  let day_31 = recurrence.expand(monthly(1, 5), dt(2024, 1, 31, 12, 0, 0), zone)
  assert utc_list(day_31) == [1706720400, 1711900800, 1717171200, 1722441600, 1725120000]
  assert local_list(day_31) == [
    20240131120000,
    20240331120000,
    20240531120000,
    20240731120000,
    20240831120000,
  ]
  let day_31_interval = recurrence.expand(monthly(2, 4), dt(2024, 8, 31, 12, 0, 0), zone)
  assert utc_list(day_31_interval) == [1725120000, 1730390400, 1735664400, 1756659600]
  assert local_list(day_31_interval) == [
    20240831120000,
    20241031120000,
    20241231120000,
    20250831120000,
  ]
  let day_30 = recurrence.expand(monthly(1, 4), dt(2024, 1, 30, 12, 0, 0), zone)
  assert utc_list(day_30) == [1706634000, 1711814400, 1714492800, 1717084800]
  assert local_list(day_30) == [
    20240130120000,
    20240330120000,
    20240430120000,
    20240530120000,
  ]
  let year_end = recurrence.expand(monthly(1, 4), dt(2024, 12, 31, 12, 0, 0), zone)
  assert utc_list(year_end) == [1735664400, 1738342800, 1743440400, 1748710800]
  assert local_list(year_end) == [
    20241231120000,
    20250131120000,
    20250331120000,
    20250531120000,
  ]
}

test expand_monthly_leap_days {
  let zone = synthetic_zone()
  let nonleap = recurrence.expand(monthly(1, 4), dt(2023, 1, 29, 12, 0, 0), zone)
  assert utc_list(nonleap) == [1675011600, 1680109200, 1682787600, 1685379600]
  assert local_list(nonleap) == [
    20230129120000,
    20230329120000,
    20230429120000,
    20230529120000,
  ]
  let leap_interval = recurrence.expand(monthly(12, 3), dt(2024, 2, 29, 12, 0, 0), zone)
  assert utc_list(leap_interval) == [1709226000, 1835456400, 1961686800]
  assert local_list(leap_interval) == [20240229120000, 20280229120000, 20320229120000]
  let leap_century = recurrence.expand(monthly(12, 2), dt(2096, 2, 29, 12, 0, 0), zone)
  assert utc_list(leap_century) == [3981373200, 4233747600]
  assert local_list(leap_century) == [20960229120000, 21040229120000]
}

test expand_monthly_interval_and_transitions {
  let zone = synthetic_zone()
  let stepped = recurrence.expand(monthly(3, 4), dt(2024, 1, 15, 9, 0, 0), zone)
  assert utc_list(stepped) == [1705327200, 1713186000, 1721048400, 1728997200]
  assert local_list(stepped) == [20240115090000, 20240415090000, 20240715090000, 20241015090000]
  let gap = recurrence.expand(monthly(1, 4), dt(2024, 1, 10, 2, 30, 0), zone)
  assert utc_list(gap) == [1704871800, 1707550200, 1710055800, 1712730600]
  assert local_list(gap) == [
    20240110023000,
    20240210023000,
    20240310023000,
    20240410023000,
  ]
  let fold = recurrence.expand(monthly(1, 4), dt(2024, 9, 3, 1, 30, 0), zone)
  assert utc_list(fold) == [1725341400, 1727933400, 1730611800, 1733207400]
  assert local_list(fold) == [
    20240903013000,
    20241003013000,
    20241103013000,
    20241203013000,
  ]
}

test reject_invalid_monthly_rules_and_expansions {
  let zone = synthetic_zone()
  let byday_rule = recurrence.Rule(
    frequency: recurrence.Monthly,
    interval: 1,
    count: 2,
    by_days: [0],
  )
  assert recurrence.expand(byday_rule, dt(2024, 1, 31, 12, 0, 0), zone) is Err(.UnsupportedRule)
  let invalid_start = recurrence.expand(monthly(1, 2), dt(2023, 2, 29, 12, 0, 0), zone)
  assert invalid_start == error_result(.Timezone(timezone.InvalidDateTime))
  let bad_day = recurrence.expand(monthly(1, 2), dt(2024, 4, 31, 12, 0, 0), zone)
  assert bad_day == error_result(.Timezone(timezone.InvalidDateTime))
  let overflow = recurrence.expand(monthly(1, 2), dt(9999, 12, 31, 12, 0, 0), fixed_zone(0))
  assert overflow == error_result(.Timezone(timezone.OutOfRange))
  let zero_interval = recurrence.expand(monthly(0, 2), dt(2024, 1, 31, 12, 0, 0), zone)
  assert zero_interval is Err(.InvalidInterval)
  let long_interval = recurrence.expand(
    monthly(recurrence.MAX_INTERVAL + 1, 2),
    dt(2024, 1, 31, 12, 0, 0),
    zone,
  )
  assert long_interval is Err(.InvalidInterval)
  let zero_count = recurrence.expand(monthly(1, 0), dt(2024, 1, 31, 12, 0, 0), zone)
  assert zero_count is Err(.InvalidCount)
  let too_many = recurrence.expand(
    monthly(1, recurrence.MAX_COUNT + 1),
    dt(2024, 1, 31, 12, 0, 0),
    zone,
  )
  assert too_many is Err(.InvalidCount)
}

test reject_unsynchronized_and_invalid_expansions {
  let zone = synthetic_zone()
  let daily_unsynced = recurrence.expand(daily(1, 2, [0]), dt(2024, 3, 5, 9, 0, 0), zone)
  assert daily_unsynced is Err(.UnsyncedStart)
  let weekly_unsynced = recurrence.expand(weekly(1, 2, [2]), dt(2024, 3, 4, 9, 0, 0), zone)
  assert weekly_unsynced is Err(.UnsyncedStart)
  let invalid_date = recurrence.expand(daily(1, 2, []), dt(2023, 2, 29, 0, 0, 0), zone)
  assert invalid_date == error_result(.Timezone(timezone.InvalidDateTime))
  let unsorted = timezone.Timezone(
    -18000,
    [
      timezone.Transition(at: 1730613600, from_offset: -18000, to_offset: -14400),
      timezone.Transition(at: 1710054000, from_offset: -14400, to_offset: -18000),
    ],
  )
  let bad_zone = recurrence.expand(daily(1, 2, []), dt(2024, 3, 4, 9, 0, 0), unsorted)
  assert bad_zone == error_result(.Timezone(timezone.InvalidTransition))
  let overflow = recurrence.expand(daily(1, 5, []), dt(9999, 12, 30, 12, 0, 0), fixed_zone(0))
  assert overflow == error_result(.Timezone(timezone.OutOfRange))
  let zero_interval = recurrence.expand(daily(0, 2, []), dt(2024, 3, 4, 9, 0, 0), zone)
  assert zero_interval is Err(.InvalidInterval)
  let zero_count = recurrence.expand(daily(1, 0, []), dt(2024, 3, 4, 9, 0, 0), zone)
  assert zero_count is Err(.InvalidCount)
  let too_many = recurrence.expand(
    daily(1, recurrence.MAX_COUNT + 1, []),
    dt(2024, 3, 4, 9, 0, 0),
    zone,
  )
  assert too_many is Err(.InvalidCount)
  let long_interval = daily(recurrence.MAX_INTERVAL + 1, 2, [])
  assert recurrence.expand(long_interval, dt(2024, 3, 4, 9, 0, 0), zone) is Err(.InvalidInterval)
  let bad_day = recurrence.expand(daily(1, 2, [7]), dt(2024, 3, 4, 9, 0, 0), zone)
  assert bad_day is Err(.InvalidRule)
  let duplicate_day = recurrence.expand(daily(1, 2, [1, 1]), dt(2024, 3, 4, 9, 0, 0), zone)
  assert duplicate_day is Err(.InvalidRule)
  let negative_day = recurrence.expand(daily(1, 2, [-1]), dt(2024, 3, 4, 9, 0, 0), zone)
  assert negative_day is Err(.InvalidRule)
}

test reject_repeated_utc_instant_across_skipped_day {
  let jump = timezone.Transition(at: 1325239200, from_offset: -36000, to_offset: 50400)
  let zone = timezone.Timezone(-36000, [jump])
  let start = dt(2011, 12, 29, 12, 0, 0)
  assert recurrence.expand(daily(1, 3, []), start, zone) is Err(.UnsupportedRule)
  assert recurrence.expand(weekly(1, 3, [3, 4, 5]), start, zone) is Err(.UnsupportedRule)
}
