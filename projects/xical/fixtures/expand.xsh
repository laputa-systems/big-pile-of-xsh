##! Expansion workloads. `events N` expands N weekly events in New York time for one
##! month, `daily N` one daily event for N days, and `yearly N` one yearly rule for
##! N years. `parse N` only builds and parses the calendar of `events N`.
use calendar
use occurrences

const NORTH = "BEGIN:VTIMEZONE\r\nTZID:N\r\nBEGIN:DAYLIGHT\r\nTZOFFSETFROM:-0500\r\nTZOFFSETTO:-0400\r\n"
  + "DTSTART:20070311T020000\r\nRRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU\r\nEND:DAYLIGHT\r\n"
  + "BEGIN:STANDARD\r\nTZOFFSETFROM:-0400\r\nTZOFFSETTO:-0500\r\nDTSTART:20071104T020000\r\n"
  + "RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n"

pure event(index: Int, start: Str, rule: Str) -> Str {
  f"BEGIN:VEVENT\r\nUID:{index}\r\nDTSTAMP:20240101T000000Z\r\nDTSTART;TZID=N:{start}\r\nDURATION:PT1H\r\nRRULE:{rule}\r\nEND:VEVENT\r\n"
}

cli main(mode: Str, count: Int) [error] {
  # From 2024-01-01 on; the first event starts on Monday 2020-01-06.
  let from = 1704067200
  var to = from + 31 * 86400
  var events = []
  if mode == "daily" {
    events = [event(0, "20240101T090000", "FREQ=DAILY")]
    to = from + count * 86400
  }

  if mode == "yearly" {
    events = [event(0, "20240105T090000", "FREQ=YEARLY;BYDAY=1FR")]
    to = from + count * 31556952
  }

  if mode in ["events", "parse"] {
    events = [event(index, "20200106T090000", "FREQ=WEEKLY;BYDAY=MO,TH") for index in range(count)]
  }

  let text = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//xical//expand//EN\r\n" + NORTH + events.join("") + "END:VCALENDAR\r\n"
  guard let source = calendar.parse(bytes.from_text(text)) else { |error| fail calendar.describe(error) }
  if mode == "parse" {
    print f"{source.components.len()} components"
  } else {
    guard let found = occurrences.expand(source, from, to) else { |error| fail occurrences.describe(error) }
    print f"{found.len()} occurrences"
  }
}
