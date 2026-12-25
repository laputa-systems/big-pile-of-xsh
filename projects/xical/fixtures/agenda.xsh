##! Print what a calendar file holds between two UTC dates, the second one excluded.
##! --free-busy writes the busy time of those days as a calendar with a VFREEBUSY instead.
##! --zoneinfo names a directory of compiled tzdata for the zones the file does not define.
use busy
use calendar
use content
use occurrences
use timezone
use tzif
use values

pure clock(at: Int) -> Str {
  let time = occurrences.wall_time({component: 0, start: at, end: at, wall: at})
  f"{time.year:04}-{time.month:02}-{time.day:02} {time.hour:02}:{time.minute:02}Z"
}

pure date(time: timezone.DateTime) -> Str { f"{time.year:04}-{time.month:02}-{time.day:02}" }

pure line(source: calendar.Calendar, found: occurrences.Occurrence) -> Result[Str, calendar.CalendarError] {
  let component = source.components[found.component]
  let summary = calendar.property(component, "SUMMARY")?
  let title = if summary == null { "(untitled)" } else { content.decode_text(summary.value) ?? summary.value }
  let local = occurrences.wall_time(found)
  let days = (found.end - found.start) / 86400
  let event = calendar.event(component)?
  let start = event.start
  return Ok(title) when start == null
  match start.form {
    values.DateOnly => Ok(f"{date(local)} all day, {days} days  {title}")
    values.Zoned(tzid) => Ok(
      f"{date(local)} {local.hour:02}:{local.minute:02} {tzid} ({clock(found.start)} to {clock(found.end)})  {title}",
    )
    values.Utc => Ok(f"{date(local)} {local.hour:02}:{local.minute:02} UTC to {clock(found.end)}  {title}")
    values.Floating => Ok(f"{date(local)} {local.hour:02}:{local.minute:02} local  {title}")
  }
}

proc midnight(text: Str) -> Result[Int] {
  guard let time = values.parse_time(
    {
      name: "DAY",
      parameters: [{name: "VALUE", values: ["DATE"]}],
      value: text.replace("-", with: ""),
    },
  ) else { fail f"not a date: {text}" }
  guard let seconds = timezone.utc_seconds(time.civil) else { fail f"not a date: {text}" }
  Ok(seconds)
}

cli main(input: Path, from: Str, to: Str, zoneinfo = "", free_busy = false) [fs, time, error, io] {
  guard let parsed = calendar.parse(input.read_bytes()?) else { |error| fail calendar.describe(error) }
  let start = midnight(from)?
  let end = midnight(to)?
  var source = parsed
  if zoneinfo != "" {
    let last_year = timezone.civil_day(end / 86400).year
    source = tzif.complete(parsed, fp"{zoneinfo}", last_year) ?? { |error| fail tzif.describe(error) }
  }

  if free_busy {
    guard let taken = busy.find(source, start, end) else { |error| fail occurrences.describe(error) }
    let made = busy.component(taken, f"busy-{start}-{end}@{input.name()}", time.now() / 1000000000, start, end)
    guard let text = calendar.emit(calendar.Calendar([source.components[0], made])) else { |error|
      fail calendar.describe(error)
    }
    io.write_stdout_bytes(bytes.from_text(text))
    return
  }

  guard let found = occurrences.expand(source, start, end) else { |error| fail occurrences.describe(error) }
  for occurrence in found {
    guard let text = line(source, occurrence) else { |error| fail calendar.describe(error) }
    print $text
  }
}
