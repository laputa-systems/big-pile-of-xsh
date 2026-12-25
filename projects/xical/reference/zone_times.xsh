##! Answers queries about the zones of a tzdata release, for reference/tzdata.py.
##!
##! Usage: xsh reference/zone_times.xsh DIRECTORY QUERIES
##! A line "zone NAME FIRST LAST" resolves a zone for those years. Each "at SECONDS" after it
##! prints the local time then and the UTC time that this local time names, and each
##! "local SECONDS" the UTC time of a local time given as if it were UTC.

use calendar
use timezone
use tzif
use zones

pure text(time: timezone.DateTime) -> Str {
  f"{time.year:04}-{time.month:02}-{time.day:02} {time.hour:02}:{time.minute:02}:{time.second:02}"
}

cli main(directory: Path, queries: Path) [fs, error] {
  guard let empty = calendar.parse(b"BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//xical//zones//EN\r\nBEGIN:VEVENT\r\nUID:one\r\nDTSTAMP:20260101T000000Z\r\nDTSTART:20260101T000000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n") else { fail "no calendar" }
  var zone: zones.Zone? = null
  for line in queries.lines()? {
    let fields = line.split(" ")
    if fields[0] == "zone" {
      let file = tzif.parse((directory / fields[1]).read_bytes()?)?
      let first = fields[2] as Int
      let last = fields[3] as Int
      let source = calendar.Calendar(empty.components + tzif.definition(fields[1], file, first, last)?)
      # The definition has to survive being written and read.
      guard let written = calendar.emit(source) else { |error| fail f"cannot write {fields[1]}: {calendar.describe(error)}" }
      guard let again = calendar.parse(bytes.from_text(written)) else { fail f"cannot read {fields[1]}" }
      guard let found = zones.resolve(again, fields[1], first, last) else { |error| fail zones.describe(error) }
      zone = found
      print $line
      continue
    }

    guard let current = zone else { fail "no zone" }
    let seconds = fields[1] as Int
    let civil = if fields[0] == "at" {
      zones.local(current, seconds) ?? { |error| fail zones.describe(error) }
    } else {
      timezone.to_local(timezone.Timezone(0, []), seconds) ?? { |_| fail "no such time" }
    }
    let back = zones.instant(current, civil) ?? { |error| fail zones.describe(error) }
    print f"{text(civil)} {back}"
  }
}
