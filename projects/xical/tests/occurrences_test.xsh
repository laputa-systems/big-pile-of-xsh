use calendar
use occurrences
use rules

const START = "DTSTART:20240105T090000Z\r\n"

# 2024-01-01 and 2025-01-01.
const FROM = 1704067200

const TO = 1735689600

pure event(uid: Str, body: Str) -> Str {
  f"BEGIN:VEVENT\r\nUID:{uid}\r\nDTSTAMP:20240101T000000Z\r\n{body}END:VEVENT\r\n"
}

pure source(components: Str) -> calendar.Calendar {
  let text = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//xical//test//EN\r\n" + components + "END:VCALENDAR\r\n"
  calendar.parse(bytes.from_text(text)) ?? calendar.Calendar([])
}

pure starts(components: Str, from = FROM, to = TO, limit = occurrences.DEFAULT_LIMIT) -> List[Int] {
  let found = occurrences.expand(source(components), from, to, limit:) ?? []
  [occurrence.start for occurrence in found]
}

pure refusal(components: Str, from = FROM, to = TO, limit = occurrences.DEFAULT_LIMIT) -> Str {
  match occurrences.expand(source(components), from, to, limit:) {
    Ok(found) => f"{found.len()} occurrences"
    Err(error) => occurrences.describe(error)
  }
}

pure rule_refusal(rule: Str, start = START) -> Str {
  event("u", start + f"RRULE:{rule}\r\n") |> refusal(_)
}

pure zone(tzid: Str, first: Str, second: Str) -> Str {
  f"BEGIN:VTIMEZONE\r\nTZID:{tzid}\r\n"
    + f"BEGIN:DAYLIGHT\r\nTZOFFSETFROM:-0500\r\nTZOFFSETTO:-0400\r\nDTSTART:{first}\r\nEND:DAYLIGHT\r\n"
    + f"BEGIN:STANDARD\r\nTZOFFSETFROM:-0400\r\nTZOFFSETTO:-0500\r\nDTSTART:{second}\r\nEND:STANDARD\r\n"
    + "END:VTIMEZONE\r\n"
}

# The start, end and local time of each occurrence.
pure times(components: Str) -> List[List[Int]] {
  let found = occurrences.expand(source(components), FROM, TO) ?? []
  [[occurrence.start, occurrence.end, occurrence.wall] for occurrence in found]
}

pure onset(name: Str, month: Int, before: Str, after: Str) -> Str {
  f"BEGIN:{name}\r\nTZOFFSETFROM:{before}\r\nTZOFFSETTO:{after}\r\nDTSTART:2010{month:02}01T030000\r\n"
    + f"RRULE:FREQ=YEARLY\r\nEND:{name}\r\n"
}

pure wrapped(onsets: Str) -> Str { "BEGIN:VTIMEZONE\r\nTZID:M\r\n" + onsets + "END:VTIMEZONE\r\n" }

# Printed by reference/occurrences.c for the agenda.ics case of `dev/oracle xical`,
# as component, start, end and local time. The night of March 10 has no 02:30, so
# the fifth backup is on March 12.
test the_agenda_matches_libical { |ctx|
  let input = (ctx.core_dir / p"fixtures/agenda.ics").read_bytes()?
  let parsed = calendar.parse(input) ?? calendar.Calendar([])
  let found = occurrences.expand(parsed, 1709078400, 1710720000) ?? []
  assert [[item.component, item.start, item.end, item.wall] for item in found] == [
    [4, 1709129700, 1709130600, 1709111700],
    [10, 1709164800, 1709251200, 1709164800],
    [8, 1709222400, 1709226000, 1709222400],
    [4, 1709302500, 1709303400, 1709284500],
    [4, 1709561700, 1709562600, 1709543700],
    [4, 1709734500, 1709735400, 1709716500],
    [7, 1709796600, 1709799300, 1709778600],
    [9, 1709856000, 1710460800, 1709856000],
    [7, 1709883000, 1709885700, 1709865000],
    [7, 1709969400, 1709972100, 1709951400],
    [7, 1710138600, 1710141300, 1710124200],
    [5, 1710180000, 1710181800, 1710165600],
    [7, 1710225000, 1710227700, 1710210600],
    [4, 1710508500, 1710509400, 1710494100],
    [8, 1710518400, 1710522000, 1710518400],
  ]
}

test unsupported_and_invalid_rules_are_named {
  for part in [
    "BYSECOND=0",
    "BYMINUTE=0",
    "BYHOUR=9",
    "BYYEARDAY=5",
    "BYWEEKNO=1",
    "RSCALE=GREGORIAN",
    "SKIP=OMIT",
  ] {
    assert rule_refusal("FREQ=YEARLY;" + part) == f"unsupported-rule:{part.split("=")[0]} in u"
  }

  for name in ["SECONDLY", "MINUTELY", "HOURLY"] {
    assert rule_refusal("FREQ=" + name) == "unsupported-rule:FREQ in u"
  }

  assert rule_refusal("FREQ=YEARLY;BYMONTHDAY=5") == "unsupported-rule:BYMONTHDAY in u"
  assert rule_refusal("FREQ=DAILY;INTERVAL=1025") == "rule-limit:INTERVAL in u"
  # Valid by the RFC grammar, but above this library's limits.
  assert rule_refusal("FREQ=DAILY;INTERVAL=1000000") == "rule-limit:INTERVAL in u"
  assert rule_refusal("FREQ=DAILY;COUNT=1000000") == "rule-limit:COUNT in u"
  assert rule_refusal("FREQ=DAILY;COUNT=99999999999999999999") == "rule-limit:COUNT in u"
  assert rule_refusal("FREQ=DAILY;COUNT=999999") == "362 occurrences"
  assert rule_refusal("FREQ=DAILY;INTERVAL=1024") == "1 occurrences"
  let invalid: Map[Str] = {
    "BYDAY=FR": "FREQ",
    "FREQ=OFTEN": "FREQ",
    "FREQ=DAILY;FREQ=DAILY": "FREQ",
    "FREQ=DAILY;": "RRULE",
    "FREQ=DAILY;X=1": "RRULE",
    "FREQ=DAILY;COUNT=": "RRULE",
    "FREQ=DAILY;COUNT=0": "COUNT",
    "FREQ=DAILY;COUNT=-1": "COUNT",
    "FREQ=DAILY;COUNT=2;UNTIL=20240110T090000Z": "COUNT",
    "FREQ=DAILY;INTERVAL=0": "INTERVAL",
    "FREQ=DAILY;INTERVAL=1.5": "INTERVAL",
    "FREQ=DAILY;UNTIL=20240110": "UNTIL",
    "FREQ=DAILY;UNTIL=20240110T090000": "UNTIL",
    "FREQ=DAILY;UNTIL=20240104T090000Z": "UNTIL",
    "FREQ=DAILY;WKST=XX": "WKST",
    "FREQ=DAILY;BYMONTH=13": "BYMONTH",
    "FREQ=DAILY;BYMONTH=1,1": "BYMONTH",
    "FREQ=DAILY;BYMONTH=-1": "BYMONTH",
    "FREQ=DAILY;BYMONTHDAY=0": "BYMONTHDAY",
    "FREQ=DAILY;BYMONTHDAY=32": "BYMONTHDAY",
    "FREQ=WEEKLY;BYMONTHDAY=5": "BYMONTHDAY",
    "FREQ=WEEKLY;BYDAY=1FR": "BYDAY",
    "FREQ=MONTHLY;BYDAY=0FR": "BYDAY",
    "FREQ=MONTHLY;BYDAY=54FR": "BYDAY",
    "FREQ=MONTHLY;BYDAY=F": "BYDAY",
    "FREQ=MONTHLY;BYDAY=FR,": "BYDAY",
    "FREQ=MONTHLY;BYSETPOS=1": "BYSETPOS",
    "FREQ=MONTHLY;BYDAY=FR;BYSETPOS=367": "BYSETPOS",
  }
  for {key, value} in invalid {
    assert rule_refusal(key) == f"invalid-rule:{value} in u"
  }

  let long = "FREQ=DAILY;COUNT=" + ["1" for _ in range(rules.MAX_RULE_LENGTH)].join("")
  assert rule_refusal(long) == "invalid-rule:RRULE in u"
}

test a_start_its_rule_does_not_give_is_refused {
  assert rule_refusal("FREQ=WEEKLY;BYDAY=MO") == "unsynced-start in u"
  assert rule_refusal("FREQ=MONTHLY;BYDAY=FR;BYSETPOS=2") == "unsynced-start in u"
  # 02:30 does not exist on March 10.
  let north = zone("N", "20240310T020000", "20241103T020000")
  let gap = event("u", "DTSTART;TZID=N:20240310T023000\r\nRRULE:FREQ=DAILY\r\n")
  assert refusal(north + gap) == "unsynced-start in u"
  assert starts(north + event("u", "DTSTART;TZID=N:20240310T023000\r\n")) == [1710055800]
}

test unsupported_event_properties_are_named {
  let cases: Map[Str] = {
    "RRULE:FREQ=DAILY\r\nRRULE:FREQ=WEEKLY\r\n": "repeated-property:RRULE",
    "EXRULE:FREQ=DAILY\r\n": "unsupported-property:EXRULE",
    "RDATE;VALUE=PERIOD:20240110T090000Z/PT1H\r\n": "unsupported-property:RDATE",
    "RDATE:20240110T090000Z,2024\r\n": "invalid-time:RDATE",
    "RDATE:20240110T090000\r\n": "mismatched-type:RDATE",
    "EXDATE;VALUE=DATE:20240105\r\n": "mismatched-type:EXDATE",
    "EXDATE;TZID=Nowhere:20240105T090000\r\n": "missing-zone:Nowhere",
    "RECURRENCE-ID;RANGE=THISANDFUTURE:20240105T090000Z\r\n": "unsupported-property:RECURRENCE-ID;RANGE",
    "RECURRENCE-ID:20240105T090000Z\r\nRRULE:FREQ=DAILY\r\n": "unsupported-property:RECURRENCE-ID with RRULE",
    "RECURRENCE-ID:20240105T090000Z\r\nRDATE:20240106T090000Z\r\n": "unsupported-property:RECURRENCE-ID with RDATE",
    "DURATION:P3661D\r\n": "too-long",
    "DURATION:P3660DT1S\r\n": "too-long",
    "DURATION:P3660DT87840H\r\n": "too-long",
    "DURATION:PT87840H0M1S\r\n": "too-long",
    "DURATION:P3660D\r\n": "1 occurrences",
    "DURATION:P3659DT24H\r\n": "1 occurrences",
  }
  for {key, value} in cases {
    let expected = if value.starts_with("missing-zone") or value == "1 occurrences" { value } else { value + " in u" }
    assert refusal(event("u", START + key)) == expected
  }
}

test overrides_replace_and_cancel_instances {
  let master = event("u", START + "RRULE:FREQ=DAILY;COUNT=3\r\n")
  let moved = event("u", "RECURRENCE-ID:20240106T090000Z\r\nDTSTART:20240106T120000Z\r\n")
  let gone = event("u", "RECURRENCE-ID:20240107T090000Z\r\nDTSTART:20240107T090000Z\r\nSTATUS:CANCELLED\r\n")
  assert starts(master) == [1704445200, 1704531600, 1704618000]
  assert starts(moved + master + gone) == [1704445200, 1704542400]
  # An instance moved into the window from outside it counts, and one moved out does not.
  assert starts(master + moved, from: 1704542400, to: 1704542401) == [1704542400]
  assert starts(master + moved, from: 1704531600, to: 1704531601).is_empty()
  assert starts(event("other", START) + moved) == [1704445200, 1704542400]
  assert starts(event("u", START + "STATUS:CANCELLED\r\n")).is_empty()
  assert refusal(master + master) == "repeated-event in u"
  assert refusal(master + moved + moved) == "repeated-override in u"
  let dated = event("u", "RECURRENCE-ID;VALUE=DATE:20240106\r\nDTSTART:20240106T120000Z\r\n")
  assert refusal(master + dated) == "mismatched-type:RECURRENCE-ID in u"
}

# A cancelled event is not expanded, so its rule cannot exceed a limit.
test a_cancelled_event_costs_no_occurrences {
  let endless = event("u", START + "RRULE:FREQ=DAILY\r\nSTATUS:CANCELLED\r\n")
  let other = event("other", START)
  assert refusal(endless + other, limit: 1) == "1 occurrences"
  let distant = event("u", "DTSTART:10000105T090000Z\r\nRRULE:FREQ=DAILY;COUNT=900000\r\nSTATUS:CANCELLED\r\n")
  assert refusal(distant + other) == "1 occurrences"
  let moved = event("u", "RECURRENCE-ID:20240106T090000Z\r\nDTSTART:20240106T120000Z\r\n")
  assert starts(endless + moved, limit: 1) == [1704542400]
  assert starts(moved + endless, limit: 1) == [1704542400]
}

# Printed by reference/occurrences.c for these events, as start, end and local time.
test an_rdate_is_stated_in_the_zone_of_its_event {
  let north = zone("N", "20240310T020000", "20241103T020000")
  let start = "DTSTART;TZID=N:20240301T090000\r\nDURATION:P1D\r\n"
  # Days from a UTC time have 24 hours; those from a local time follow the clock.
  assert times(north + event("u", start + "RDATE:20240309T140000Z,20241102T130000Z\r\n")) == [
    [1709301600, 1709388000, 1709283600],
    [1709992800, 1710079200, 1709974800],
    [1730552400, 1730638800, 1730538000],
  ]
  assert times(north + event("u", start + "RDATE;TZID=N:20240309T090000,20241102T090000\r\n")) == [
    [1709301600, 1709388000, 1709283600],
    [1709992800, 1710075600, 1709974800],
    [1730552400, 1730642400, 1730538000],
  ]
  let utc = times(north + event("u", START + "RDATE;TZID=N:20240701T090000\r\n"))
  assert [item[0] - item[2] for item in utc] == [0, 0]
}

test windows_are_half_open {
  let hour = event("u", START + "DURATION:PT1H\r\n")
  assert starts(hour, from: 1704448799, to: 1704448800).len() == 1
  assert starts(hour, from: 1704448800, to: 1704448801).is_empty()
  assert starts(hour, from: 1704445199, to: 1704445200).is_empty()
  let moment = event("u", START)
  assert starts(moment, from: 1704445200, to: 1704445201).len() == 1
  assert starts(moment, from: 1704445199, to: 1704445200).is_empty()
  assert refusal(moment, from: 5, to: 5) == "invalid-window"
  assert refusal(moment, from: FROM, to: 253402300800) == "invalid-window"
}

test expansion_is_bounded {
  let daily = event("u", START + "RRULE:FREQ=DAILY\r\n")
  assert refusal(daily, limit: 361) == "too-many-occurrences"
  assert refusal(daily, limit: 362) == "362 occurrences"
  assert refusal(daily, limit: 0) == "invalid-limit"
  assert refusal(daily, limit: 100001) == "invalid-limit"
  # This window opens 8,999 years after the rule starts. Without COUNT the
  # days before it are not visited.
  let old = event("u", "DTSTART:10000105T090000Z\r\nRRULE:FREQ=DAILY\r\n")
  assert starts(old, from: 253370764800, to: 253370937600).len() == 2
  let counted = event("u", "DTSTART:10000105T090000Z\r\nRRULE:FREQ=DAILY;COUNT=900000\r\n")
  assert refusal(counted) == "too-many-periods"
  let north = zone("N", "20240310T020000", "20241103T020000")
  let ancient = event("u", "DTSTART;TZID=N:15000105T090000\r\nRRULE:FREQ=YEARLY\r\n")
  assert refusal(north + ancient) == "zone-span:N"
  let hasty = zone("N", "20240310T020000", "20240311T020000")
  assert refusal(hasty + event("u", "DTSTART;TZID=N:20240105T090000\r\n")) == "close-changes:N"
}

test a_calendar_with_many_zones_is_expanded {
  let count = 300
  let many = [zone(f"Z{index}", "20240310T020000", "20241103T020000") for index in range(count)]
  let events = [event(f"{index}", f"DTSTART;TZID=Z{index}:20240105T090000\r\n") for index in range(count)]
  assert refusal(many.join("") + events.join("")) == "300 occurrences"
  let twice = zone("Z0", "20240310T020000", "20241103T020000")
  assert refusal(many.join("") + twice + events[1]) == "1 occurrences"
  assert refusal(many.join("") + twice + events[0]) == "repeated-zone:Z0"
}

# Four changes a year fit any span up to 248 years, and six a year do not.
test a_zone_has_at_most_128_changes_in_31_years {
  let twice = onset("DAYLIGHT", 3, "+0000", "+0100") + onset("STANDARD", 6, "+0100", "+0000")
  let more = onset("DAYLIGHT", 8, "+0000", "+0100") + onset("STANDARD", 10, "+0100", "+0000")
  let most = onset("DAYLIGHT", 11, "+0000", "+0100") + onset("STANDARD", 12, "+0100", "+0000")
  let daily = event("u", "DTSTART;TZID=M:20110103T090000\r\n")
  let far = 5000000000
  assert refusal(wrapped(twice + more) + daily, from: far, to: far + 1) == "0 occurrences"
  assert refusal(wrapped(twice + more + most) + daily, from: far, to: far + 1) == "too-many-transitions"
}
