use calendar
use timezone
use values
use zones

const EASTERN = "BEGIN:DAYLIGHT\r\nTZOFFSETFROM:-0500\r\nTZOFFSETTO:-0400\r\nDTSTART:20070311T020000\r\n"
  + "RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU\r\nEND:DAYLIGHT\r\n"
  + "BEGIN:STANDARD\r\nTZOFFSETFROM:-0400\r\nTZOFFSETTO:-0500\r\nDTSTART:20071104T020000\r\n"
  + "RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU\r\nEND:STANDARD\r\n"

pure at(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> timezone.DateTime {
  {
    year,
    month,
    day,
    hour,
    minute,
    second: 0,
  }
}

pure zone_text(tzid: Str, observances: Str) -> Str {
  f"BEGIN:VTIMEZONE\r\nTZID:{tzid}\r\n{observances}END:VTIMEZONE\r\n"
}

pure source(definitions: Str) -> calendar.Calendar {
  let text = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//xical//test//EN\r\n" + definitions + "END:VCALENDAR\r\n"
  calendar.parse(bytes.from_text(text)) ?? calendar.Calendar([])
}

# The error from resolving a one-observance zone for 2010 through 2020.
pure refusal(observance: Str) -> Str {
  let text = f"BEGIN:STANDARD\r\n{observance}END:STANDARD\r\n"
  match zones.resolve(source(zone_text("Z", text)), "Z", 2010, 2020) {
    Ok(_) => "accepted"
    Err(error) => zones.describe(error)
  }
}

pure instant_of(zone: zones.Zone, civil: timezone.DateTime) -> Int {
  zones.instant(zone, civil) ?? -1
}

# Expected instants are what reference/calendar.c prints for
# fixtures/valid/offset_changes.ics. libical alone gives earlier ends for events 12
# and 14 to 16, whose end is the second 01:30 or 01:00 of November 3.
test event_ends_cross_offset_changes_like_libical { |ctx|
  let input = (ctx.core_dir / p"fixtures/valid/offset_changes.ics").read_bytes()?
  let parsed = calendar.parse(input) ?? calendar.Calendar([])
  let expected = [
    [1710003600, 1710086400],
    [1710003600, 1710090000],
    [1709969400, 1710055800],
    [1709969400, 1710059400],
    [1710043200, 1710057600],
    [1710055800, 1710059400],
    [1710052200, 1710055800],
    [1710052200, 1710054000],
    [1730563200, 1730653200],
    [1730563200, 1730649600],
    [1730525400, 1730611800],
    [1730525400, 1730615400],
    [1730608200, 1730611800],
    [1730608200, 1730615400],
    [1730611800, 1730615400],
    [1730611800, 1730613600],
    [1730606400, 1730617200],
    [1735705800, 1735709400],
    [1709218800, 1709823600],
    [1709305200, 1731682800],
    [2204168400, 2204267415],
    [1730608200, 1730611800],
  ]
  let actual: List[List[Int]] = collect {
    for component in parsed.components {
      continue when component.name != "VEVENT"
      guard let event = calendar.event(component) else {
        fail "the fixture has a bad event"
      }
      guard let instants = zones.event_instants(parsed, event) ?? null else {
        fail f"no instants for {event.uid}"
      }
      yield [instants.start, instants.end]
    }
  }

  assert actual == expected
}

test gaps_and_folds_follow_rfc_5545 {
  guard let zone = zones.resolve(source(zone_text("Z", EASTERN)), "Z", 2023, 2025) else { |error|
    fail zones.describe(error)
  }
  # 02:30 does not exist on March 10, and 01:30 happens twice on November 3.
  assert instant_of(zone, at(2024, 3, 10, 2, 30)) == instant_of(zone, at(2024, 3, 10, 3, 30))
  assert instant_of(zone, at(2024, 11, 3, 1, 30)) == 1730611800
  let second: Result[timezone.DateTime, zones.ZoneError] = Ok(at(2024, 11, 3, 1, 30))
  assert zones.local(zone, 1730611800) == second
  assert zones.local(zone, 1730611800 + 3600) == second
}

test zones_answer_only_inside_their_window {
  let calendar_source = source(zone_text("Z", EASTERN))
  guard let zone = zones.resolve(calendar_source, "Z", 2024, 2024) else { |error|
    fail zones.describe(error)
  }
  assert zones.instant(zone, at(2023, 12, 31, 18, 59)) == Err(zones.OutsideWindow)
  assert instant_of(zone, at(2023, 12, 31, 19, 0)) == 1704067200
  assert instant_of(zone, at(2024, 12, 31, 18, 59)) == 1735689540
  assert zones.instant(zone, at(2024, 12, 31, 19, 0)) == Err(zones.OutsideWindow)
  assert zones.local(zone, 1735689600) == Err(zones.OutsideWindow)
  assert zones.resolve(calendar_source, "Z", 2000, 2030) is Ok(_)
  assert zones.resolve(calendar_source, "Z", 2000, 2031) == Err(zones.InvalidWindow)
  assert zones.resolve(calendar_source, "Z", 2025, 2024) == Err(zones.InvalidWindow)
  assert zones.resolve(calendar_source, "Z", 1, 2) == Err(zones.InvalidWindow)
}

test zone_names_resolve_once {
  let twice = source(zone_text("Z", EASTERN) + zone_text("Z", EASTERN))
  assert zones.resolve(twice, "Z", 2024, 2024) == Err(zones.RepeatedZone("Z"))
  assert zones.resolve(twice, "z", 2024, 2024) == Err(zones.MissingZone("z"))
  let time = values.Time(.Zoned("America/New_York"), at(2024, 1, 1, 0, 0))
  assert zones.time_instant(twice, time) == Err(zones.MissingZone("America/New_York"))
  assert zones.resolve(source(zone_text("Z", "")), "Z", 2024, 2024) == Err(zones.InvalidZone)
}

test floating_and_date_values_name_no_instant {
  let empty = source(zone_text("Z", EASTERN))
  let none: Result[Int?, zones.ZoneError] = Ok(null)
  assert zones.time_instant(empty, values.Time(values.Floating, at(2024, 1, 1, 0, 0))) == none
  assert zones.time_instant(empty, values.Time(values.DateOnly, at(2024, 1, 1, 0, 0))) == none
}

test malformed_and_unsupported_observances_are_refused {
  let offsets = "TZOFFSETFROM:+0000\r\nTZOFFSETTO:+0000\r\n"
  let start = "DTSTART:20101031T020000\r\n"
  assert refusal(offsets + start) == "accepted"
  assert refusal(start + "TZOFFSETTO:+0000\r\n") == "missing-property:TZOFFSETFROM"
  assert refusal(start + "TZOFFSETFROM:+0100\r\n") == "missing-property:TZOFFSETTO"
  assert refusal(offsets) == "missing-property:DTSTART"
  assert refusal(offsets + start + start) == "repeated-property:DTSTART"
  assert refusal(offsets + "DTSTART:20101031T010000Z\r\n") == "invalid-time:DTSTART"
  assert refusal(offsets + "DTSTART;VALUE=DATE:20101031\r\n") == "invalid-time:DTSTART"
  assert refusal(offsets + start + "RDATE:20111030T010000Z\r\n") == "invalid-time:RDATE"
  for offset in ["0100", "+1", "+2400", "+0160", "+010060", "-0000", "-000000", "+01:00"] {
    assert refusal(f"{start}TZOFFSETFROM:{offset}\r\nTZOFFSETTO:+0000\r\n") == "invalid-offset:TZOFFSETFROM"
  }

  let rules: Map[Str] = {
    "FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU": "accepted",
    "FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU;UNTIL=20151025T010000Z": "accepted",
    "FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU;UNTIL=20151025T010000": "invalid-rule",
    "FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU;UNTIL=20151025": "invalid-rule",
    "FREQ=YEARLY;COUNT=2;UNTIL=20151025T010000Z": "invalid-rule",
    "FREQ=YEARLY;COUNT=0": "invalid-rule",
    "FREQ=YEARLY;COUNT=9223372036854775807": "accepted",
    "FREQ=YEARLY;COUNT=9223372036854775808": "invalid-rule",
    "FREQ=YEARLY;BYMONTH=13": "invalid-rule",
    "FREQ=YEARLY;BYMONTH=10;BYMONTH=10": "invalid-rule",
    "FREQ=YEARLY;BYMONTH=10;BYDAY=0SU": "invalid-rule",
    "FREQ=YEARLY;BYMONTH=10;BYDAY=1XX": "invalid-rule",
    "BYMONTH=10": "invalid-rule",
    "FREQ=MONTHLY": "unsupported-rule",
    "FREQ=YEARLY;INTERVAL=2": "unsupported-rule",
    "FREQ=YEARLY;BYDAY=-10SU": "unsupported-rule",
    "FREQ=YEARLY;BYMONTH=10;BYDAY=5SU": "unsupported-rule",
    "FREQ=YEARLY;BYMONTH=10;BYDAY=SU": "unsupported-rule",
    "FREQ=YEARLY;BYMONTH=3,10;BYDAY=-1SU": "unsupported-rule",
    "FREQ=YEARLY;BYMONTH=10;BYMONTHDAY=31": "unsupported-rule",
    "FREQ=YEARLY;BYMONTH=10;BYDAY=1SU": "unsynced-start",
    "FREQ=YEARLY;BYMONTH=11": "unsynced-start",
  }
  for {key, value} in rules {
    assert f"{key} {refusal(f"{offsets}{start}RRULE:{key}\r\n")}" == f"{key} {value}"
  }

  let leap = "DTSTART:20120229T020000\r\nRRULE:FREQ=YEARLY\r\n"
  assert refusal(offsets + leap) == "unsupported-rule"
}

test observances_must_chain_and_stay_bounded {
  let first = "BEGIN:STANDARD\r\nTZOFFSETFROM:+0000\r\nTZOFFSETTO:+0100\r\nDTSTART:20110101T000000\r\nEND:STANDARD\r\n"
  let broken = "BEGIN:DAYLIGHT\r\nTZOFFSETFROM:+0200\r\nTZOFFSETTO:+0300\r\nDTSTART:20120101T000000\r\nEND:DAYLIGHT\r\n"
  assert zones.resolve(source(zone_text("Z", first + broken)), "Z", 2010, 2020) == Err(zones.InconsistentOffsets)
  # Before the first onset a zone uses its TZOFFSETFROM.
  guard let zone = zones.resolve(source(zone_text("Z", first)), "Z", 2010, 2012) else { |error|
    fail zones.describe(error)
  }
  assert instant_of(zone, at(2010, 6, 1, 0, 0)) == 1275350400
  assert instant_of(zone, at(2011, 6, 1, 0, 0)) == 1306886400 - 3600
  let dates = [f"2015{month:02}{day:02}T000000" for month in range(1, 13) for day in range(1, 29)].join(",")
  let many = "BEGIN:DAYLIGHT\r\nTZOFFSETFROM:+0000\r\nTZOFFSETTO:+0100\r\nDTSTART:20150101T000000\r\n"
    + f"RDATE:{dates}\r\nEND:DAYLIGHT\r\n"
    + "BEGIN:STANDARD\r\nTZOFFSETFROM:+0100\r\nTZOFFSETTO:+0000\r\nDTSTART:20150101T120000\r\n"
    + f"RDATE:{dates.replace("T00", with: "T12")}\r\nEND:STANDARD\r\n"
  assert zones.resolve(source(zone_text("Z", many)), "Z", 2015, 2015) == Err(zones.TooManyTransitions)
}

test ended_rules_still_set_the_offset_after_them {
  # Daylight time began three times and ended twice, so it stays in force from 2002.
  let ended = "BEGIN:DAYLIGHT\r\nTZOFFSETFROM:-0500\r\nTZOFFSETTO:-0400\r\nDTSTART:20000402T020000\r\n"
    + "RRULE:FREQ=YEARLY;BYMONTH=4;BYDAY=1SU;COUNT=3\r\nEND:DAYLIGHT\r\n"
    + "BEGIN:STANDARD\r\nTZOFFSETFROM:-0400\r\nTZOFFSETTO:-0500\r\nDTSTART:20001029T020000\r\n"
    + "RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU;COUNT=2\r\nEND:STANDARD\r\n"
  guard let zone = zones.resolve(source(zone_text("Z", ended)), "Z", 2010, 2012) else { |error|
    fail zones.describe(error)
  }
  assert instant_of(zone, at(2011, 1, 1, 0, 0)) == 1293840000 + 4 * 3600
}

test onsets_at_one_instant_must_agree {
  # Both start at 2011-01-01 00:00 UTC, and each offset follows from the one before it.
  let first = "BEGIN:STANDARD\r\nTZOFFSETFROM:+0000\r\nTZOFFSETTO:+0100\r\nDTSTART:20110101T000000\r\nEND:STANDARD\r\n"
  let second = "BEGIN:DAYLIGHT\r\nTZOFFSETFROM:+0100\r\nTZOFFSETTO:+0200\r\nDTSTART:20110101T010000\r\nEND:DAYLIGHT\r\n"
  let twice = source(zone_text("Z", first + first))
  assert zones.resolve(twice, "Z", 2010, 2012) is Ok(_)
  let conflicting = source(zone_text("Z", first + second))
  assert zones.resolve(conflicting, "Z", 2010, 2012) == Err(zones.InconsistentOffsets)
}
