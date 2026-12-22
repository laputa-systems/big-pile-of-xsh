##! Expand COUNT occurrences of a daily, a weekly and a monthly rule in New York time.
use calendar
use recurrence
use timezone
use zones

cli main(count: Int) [fs, error] {
  guard let source = calendar.parse(p"fixtures/new_york.ics".read_bytes()?) else { |error|
    fail calendar.describe(error)
  }
  guard let zone = zones.resolve(source, "America/New_York", 2008, 2036) else { |error|
    fail zones.describe(error)
  }
  let start = timezone.DateTime(year: 2009, month: 1, day: 31, hour: 9, minute: 30, second: 0)
  let rules = [
    f"FREQ=DAILY;INTERVAL=3;COUNT={count}",
    f"FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SA,SU;COUNT={count}",
    f"FREQ=MONTHLY;COUNT={count / 8}",
  ]
  for line in rules {
    guard let rule = recurrence.parse_rule(line) else { fail f"rejected {line}" }
    guard let found = recurrence.expand(rule, start, zone.rules) else { fail f"could not expand {line}" }
    for {local, utc} in found { print f"{local.year:04}-{local.month:02}-{local.day:02} {utc}" }
  }
}
