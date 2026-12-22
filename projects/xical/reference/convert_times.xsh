##! Convert the sample times reference/zones.c lists, for comparison with libical.
##! A sample line holds a calendar, a TZID, `utc` or `local` and seconds, where the
##! seconds of a local time count as if it were UTC.

use calendar
use timezone
use zones

cli main(directory: Path, samples: Path) [fs, error] {
  let utc = timezone.Timezone(0, [])
  var loaded = ""
  var parsed = calendar.Calendar([])
  var zone: zones.Zone? = null
  for sample in samples.lines()? {
    let fields = sample.split(" ")
    let seconds = fields[3] as Int
    guard let civil = timezone.to_local(utc, seconds) else {
      fail f"sample out of range: {sample}"
    }
    if fields[0] != loaded {
      loaded = fields[0]
      guard let next = calendar.parse(fp"{directory}/{loaded}".read_bytes()?) else { |error|
        fail f"{loaded}: {calendar.describe(error)}"
      }
      parsed = next
      zone = null
    }

    if let current = zone {
      zone = null when civil.year <= current.first_year or civil.year >= current.last_year
    }

    if zone == null {
      let first = if civil.year > 1910 { civil.year - 1 } else { civil.year - 3 }
      guard let next = zones.resolve(parsed, fields[1], first, first + 8) else { |error|
        fail f"{sample}: {zones.describe(error)}"
      }
      zone = next
    }

    guard let current = zone else {
      fail "unreachable"
    }
    if fields[2] == "utc" {
      guard let c = zones.local(current, seconds) else { |error|
        fail f"{sample}: {zones.describe(error)}"
      }
      print f"{c.year:04}-{c.month:02}-{c.day:02} {c.hour:02}:{c.minute:02}:{c.second:02}"
    } else {
      guard let at = zones.instant(current, civil) else { |error|
        fail f"{sample}: {zones.describe(error)}"
      }
      print $at
    }
  }
}
