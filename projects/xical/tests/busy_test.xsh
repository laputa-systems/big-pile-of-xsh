use busy
use calendar
use occurrences

# 2024-01-01 and 2024-01-08, and nine o'clock on the first of them.
const FROM = 1704067200

const TO = 1704672000

const NINE = 1704099600

const HOUR = 3600

pure event(uid: Str, lines: List[Str]) -> Str {
  let body = [line + "\r\n" for line in lines].join("")
  f"BEGIN:VEVENT\r\nUID:{uid}\r\nDTSTAMP:20240101T000000Z\r\n{body}END:VEVENT\r\n"
}

pure source(events: List[Str]) -> calendar.Calendar {
  let text = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//xical//test//EN\r\n" + events.join("") + "END:VCALENDAR\r\n"
  calendar.parse(bytes.from_text(text)) ?? calendar.Calendar([])
}

pure taken(events: calendar.Calendar) -> Result[busy.Busy] {
  Ok(busy.find(events, FROM, TO) ?? { |error| fail occurrences.describe(error) })
}

test periods_are_joined_and_cut {
  let found = taken(
    source(
      [
        event("a", ["DTSTART:20240101T090000Z", "DURATION:PT1H"]),
        event("touches", ["DTSTART:20240101T100000Z", "DURATION:PT1H"]),
        event("inside", ["DTSTART:20240101T091500Z", "DURATION:PT5M"]),
        event("before", ["DTSTART:20231231T230000Z", "DURATION:PT2H"]),
        event("after", ["DTSTART:20240107T230000Z", "DURATION:P2D"]),
        event("moment", ["DTSTART:20240103T090000Z"]),
      ],
    ),
  )?
  assert [[one.start, one.end] for one in found.busy] == [[FROM, FROM + HOUR], [NINE, NINE + 2 * HOUR], [TO - HOUR, TO]]
  assert found.tentative.is_empty()
}

test free_events_take_no_time {
  let found = taken(
    source(
      [
        event("transparent", ["DTSTART:20240101T090000Z", "DURATION:PT1H", "TRANSP:TRANSPARENT"]),
        event("cancelled", ["DTSTART:20240102T090000Z", "DURATION:PT1H", "STATUS:CANCELLED"]),
        event("maybe", ["DTSTART:20240103T090000Z", "DURATION:PT1H", "STATUS:tentative", "TRANSP:OPAQUE"]),
        event("both", ["DTSTART:20240104T090000Z", "DURATION:PT1H", "STATUS:TENTATIVE", "TRANSP:TRANSPARENT"]),
      ],
    ),
  )?
  assert found.busy.is_empty()
  assert [[one.start, one.end] for one in found.tentative] == [[NINE + 2 * 86400, NINE + 2 * 86400 + HOUR]]
}

test the_component_states_the_periods {
  let events = source(
    [
      event("a", ["DTSTART:20240101T090000Z", "DURATION:PT1H"]),
      event("b", ["DTSTART:20240102T090000Z", "DURATION:PT1H", "STATUS:TENTATIVE"]),
    ],
  )
  let made = busy.component(taken(events)?, "week, one", FROM, FROM, TO)
  guard let text = calendar.emit(calendar.Calendar([events.components[0], made])) else { fail "not written" }
  assert text == [
    "BEGIN:VCALENDAR",
    "VERSION:2.0",
    "PRODID:-//xical//test//EN",
    "BEGIN:VFREEBUSY",
    "UID:week\\, one",
    "DTSTAMP:20240101T000000Z",
    "DTSTART:20240101T000000Z",
    "DTEND:20240108T000000Z",
    "FREEBUSY;FBTYPE=BUSY:20240101T090000Z/20240101T100000Z",
    "FREEBUSY;FBTYPE=BUSY-TENTATIVE:20240102T090000Z/20240102T100000Z",
    "END:VFREEBUSY",
    "END:VCALENDAR",
    "",
  ].join("\r\n")
}

test errors_of_the_expansion_are_kept {
  let refused = busy.find(source([event("a", ["DTSTART;TZID=Nowhere:20240101T090000"])]), FROM, TO)
  assert refused is Err(_)
  assert busy.find(source([]), TO, FROM) is Err(_)
}
