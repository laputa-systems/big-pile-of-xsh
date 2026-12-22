use content
use timezone
use values

pure line(name: Str, value: Str, parameters: List[content.Parameter] = []) -> content.ParameterizedLine {
  {name, parameters, value}
}

pure at(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> timezone.DateTime {
  {year, month, day, hour, minute, second}
}

pure timed(value: values.Time) -> Result[values.Time, values.ValueError] {
  Ok(value)
}

pure reread(value: values.Time) -> Result[values.Time, values.ValueError] {
  values.parse_time(values.time_line("DTEND", value)?)
}

pure rewritten(text: Str) -> Result[Str, values.ValueError] {
  values.duration_text(values.parse_duration(text)?)
}

test time_forms_stay_distinct {
  let civil = at(2024, 7, 4, 9, 0, 0)
  let floating = values.parse_time(line("DTSTART", "20240704T090000"))
  let utc = values.parse_time(line("DTSTART", "20240704T090000Z"))
  let zoned = values.parse_time(line("DTSTART", "20240704T090000", [{name: "tzid", values: ["XICAL/Synthetic"]}]))
  assert floating == timed(values.Time(values.Floating, civil))
  assert utc == timed(values.Time(values.Utc, civil))
  assert zoned == timed(values.Time(.Zoned("XICAL/Synthetic"), civil))
  let date = values.parse_time(line("DTSTART", "20240704", [{name: "VALUE", values: ["date"]}]))
  assert date == timed(values.Time(values.DateOnly, at(2024, 7, 4, 0, 0, 0)))
}

test written_times_parse_back {
  let forms = [values.Floating, values.Utc, values.Zoned("Fixed, east: plus")]
  for form in forms {
    let value = values.Time(form, at(1, 2, 3, 4, 5, 6))
    assert reread(value) == timed(value)
  }

  let date = values.Time(values.DateOnly, at(9999, 12, 31, 0, 0, 0))
  let expected: Result[content.ParameterizedLine, values.ValueError] = Ok(
    line("DTSTART", "99991231", [{name: "VALUE", values: ["DATE"]}]),
  )
  assert values.time_line("DTSTART", date) == expected
  assert reread(date) == timed(date)
}

test unwritable_times_are_rejected {
  let clocked = values.Time(values.DateOnly, at(2024, 1, 1, 9, 0, 0))
  assert values.time_line("DTSTART", clocked) == Err(values.InvalidTime)
  let impossible = values.Time(values.Utc, at(2023, 2, 29, 0, 0, 0))
  assert values.time_line("DTSTART", impossible) == Err(values.InvalidTime)
  let unnamed = values.Time(.Zoned(""), at(2024, 1, 1, 9, 0, 0))
  assert values.time_line("DTSTART", unnamed) == Err(values.InvalidZoneReference)
}

test durations_keep_their_fields_and_grammar {
  let cases = [
    ["PT0S", "PT0S"],
    ["P0D", "P0D"],
    ["P0W", "P0D"],
    ["P0DT0S", "PT0S"],
    ["P1DT0S", "P1D"],
    ["+P15DT5H0M20S", "P15DT5H0M20S"],
    ["PT1H0M30S", "PT1H0M30S"],
    ["-PT15M", "-PT15M"],
    ["P7W", "P7W"],
    ["P0DT0H0M5S", "PT5S"],
    ["PT2147483647S", "PT2147483647S"],
  ]
  for case in cases {
    let expected: Result[Str, values.ValueError] = Ok(case[1])
    assert rewritten(case[0]) == expected
  }

  let mixed = values.Span(negative: false, weeks: 1, days: 1, timed: false, hours: 0, minutes: 0, seconds: 0)
  assert values.duration_text(mixed) == Err(values.InvalidDuration)
  let untimed = values.Span(negative: false, weeks: 0, days: 1, timed: false, hours: 1, minutes: 0, seconds: 0)
  assert values.duration_text(untimed) == Err(values.InvalidDuration)
}
