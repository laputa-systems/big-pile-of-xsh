##! Named zones defined by a calendar's own VTIMEZONE components.
##! No host timezone database is read. A zone is resolved for a window of years,
##! and times outside that window are refused instead of guessed.

use calendar
use content
use timezone
use values

## A zone definition was malformed, unsupported or used outside its window.
export enum ZoneError {
    MissingZone(Str),
    RepeatedZone(Str),
    InvalidZone,
    InvalidRule,
    UnsupportedRule,
    UnsyncedStart,
    InconsistentOffsets,
    InvalidWindow,
    OutsideWindow,
    TooManyTransitions,
    MissingStart,
    EndNotAfterStart,
    Property(calendar.CalendarError),
    Civil(timezone.TimezoneError),
}

## A named zone resolved for the UTC years `first_year` through `last_year`.
export type Zone = {
  tzid: Str,
  first_year: Int,
  last_year: Int,
  rules: timezone.Timezone,
}

## The UTC instants an event starts and ends at.
export type Instants = {start: Int, end: Int}

## Widest window of years one zone may be resolved for.
export const MAX_WINDOW_YEARS = 31

## Maximum RDATE values in one STANDARD or DAYLIGHT component.
export const MAX_RDATES = 1024

# One change of offset at a UTC instant, before the changes are chained.
type Onset = {at: Int, from_offset: Int, to_offset: Int}

# A yearly rule: a month, and the nth weekday in it or the day DTSTART names.
type YearlyRule = {month: Int?, ordinal: Int, weekday: Int?, count: Int?, until: Int?}

const WEEKDAYS = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"]

const UTC = timezone.Timezone(0, [])

pure smaller(left: Int, right: Int) -> Int {
  if left < right { left } else { right }
}

pure utc_of(value: timezone.DateTime) -> Result[Int, ZoneError] {
  match timezone.utc_seconds(value) {
    Ok(seconds) => Ok(seconds)
    Err(error) => Err(Civil(error))
  }
}

pure shifted(value: timezone.DateTime, days: Int) -> Result[timezone.DateTime, ZoneError] {
  match timezone.add_days(value, days) {
    Ok(result) => Ok(result)
    Err(error) => Err(Civil(error))
  }
}

pure weekday_of(value: timezone.DateTime) -> Result[Int, ZoneError] {
  match timezone.weekday(value) {
    Ok(result) => Ok(result)
    Err(error) => Err(Civil(error))
  }
}

pure lone(component: calendar.Component, name: Str) -> Result[content.ParameterizedLine?, ZoneError] {
  match calendar.property(component, name) {
    Ok(line) => Ok(line)
    Err(error) => Err(Property(error))
  }
}

pure needed(component: calendar.Component, name: Str) -> Result[content.ParameterizedLine, ZoneError] {
  if let line = lone(component, name)? {
    return Ok(line)
  }

  Err(Property(.MissingProperty(name)))
}

pure offset_of(component: calendar.Component, name: Str) -> Result[Int, ZoneError] {
  match values.parse_offset(needed(component, name)?.value) {
    Ok(offset) => Ok(offset)
    Err(error) => Err(Property(.Value(name, error)))
  }
}

# Onsets are written as local times, which count from TZOFFSETFROM.
pure local_time(line: content.ParameterizedLine, name: Str) -> Result[timezone.DateTime, ZoneError] {
  match values.parse_time(line) {
    Ok(value) => {
      return Err(Property(.Value(name, values.InvalidTime))) unless value.form is .Floating
      Ok(value.civil)
    }
    Err(error) => Err(Property(.Value(name, error)))
  }
}

pure parse_yearly(text: Str) -> Result[YearlyRule, ZoneError] {
  return Err(InvalidRule) when text.byte_len() > 1024
  var parts: Map[Str] = {}
  for part in text.upper().split(";") {
    let pair = part.split("=")
    return Err(InvalidRule) when pair.len() != 2 or pair[1].is_empty() or pair[0] in parts
    parts[pair[0]] = pair[1]
  }

  return Err(InvalidRule) when "FREQ" not in parts
  return Err(UnsupportedRule) when (parts.get("FREQ") ?? "") != "YEARLY"
  return Err(InvalidRule) when "COUNT" in parts and "UNTIL" in parts
  var rule = YearlyRule(month: null, ordinal: 0, weekday: null, count: null, until: null)
  for {key, value} in parts {
    match key {
      "FREQ" => ()
      "BYMONTH" => {
        let month = value.parse_int_decimal() ?? 0
        return Err(UnsupportedRule) when "," in value
        return Err(InvalidRule) when month < 1 or month > 12
        rule.month = month
      }
      "BYDAY" => {
        return Err(UnsupportedRule) when "," in value or value.byte_len() < 3
        let split = value.byte_len() - 2
        let names = [index for index in range(7) if WEEKDAYS[index] == value.byte_slice(split)]
        let signed = value.byte_slice(0, split)
        let negative = signed.starts_with("-")
        let digits = if negative or signed.starts_with("+") { signed.byte_slice(1) } else { signed }
        let ordinal = digits.parse_int_decimal() ?? 0
        return Err(InvalidRule) when names.is_empty() or ordinal < 1 or ordinal > 53
        # A fifth weekday does not occur every year.
        return Err(UnsupportedRule) when ordinal > 4
        rule.weekday = names[0]
        rule.ordinal = if negative { -ordinal } else { ordinal }
      }
      "COUNT" => {
        let count = value.parse_int_decimal() ?? 0
        return Err(InvalidRule) when count < 1
        rule.count = count
      }
      "UNTIL" => {
        # RFC 5545 section 3.3.10 requires UTC here.
        let line = content.ParameterizedLine(name: "UNTIL", parameters: [], value:)
        guard let limit = values.parse_time(line) else {
          return Err(InvalidRule)
        }
        return Err(InvalidRule) unless limit.form is .Utc
        rule.until = utc_of(limit.civil)?
      }
      "INTERVAL" => return Err(UnsupportedRule) when value != "1"
      else => return Err(UnsupportedRule)
    }
  }

  return Err(UnsupportedRule) when rule.weekday != null and rule.month == null
  Ok(rule)
}

# The rule's date in one year, at DTSTART's time of day.
pure in_year(rule: YearlyRule, start: timezone.DateTime, year: Int) -> Result[timezone.DateTime, ZoneError] {
  let weekday = rule.weekday
  return Ok({...start, year}) when weekday == null
  let month = rule.month ?? start.month
  if rule.ordinal > 0 {
    let first = {...start, year, month, day: 1}
    let skip = (weekday - weekday_of(first)? + 7) % 7
    return shifted(first, skip + 7 * (rule.ordinal - 1))
  }

  let next = if month == 12 {
    {...start, year: year + 1, month: 1, day: 1}
  } else {
    {...start, year, month: month + 1, day: 1}
  }
  let last = shifted(next, -1)?
  let skip = (weekday_of(last)? - weekday + 7) % 7
  shifted(last, -skip + 7 * (rule.ordinal + 1))
}

pure onsets_of(component: calendar.Component, first_year: Int, last_year: Int) -> Result[List[Onset], ZoneError] {
  let start = local_time(needed(component, "DTSTART")?, "DTSTART")?
  let from_offset = offset_of(component, "TZOFFSETFROM")?
  let to_offset = offset_of(component, "TZOFFSETTO")?
  var instants = [utc_of(start)? - from_offset]
  for line in component.properties {
    if line.name.upper() == "RDATE" {
      for value in line.value.split(",") {
        return Err(TooManyTransitions) when instants.len() > MAX_RDATES
        instants += [utc_of(local_time({...line, value}, "RDATE")?)? - from_offset]
      }
    }
  }

  if let line = lone(component, "RRULE")? {
    let rule = parse_yearly(line.value)?
    let sample = in_year(rule, start, start.year)?
    return Err(UnsyncedStart) when sample != start or (rule.month ?? start.month) != start.month
    return Err(UnsupportedRule) when rule.weekday == null and start.month == 2 and start.day == 29
    # Expand only around the window, but reach back to the last onset before it.
    var end_year = last_year + 1
    if let count = rule.count {
      # Compared before adding, since COUNT may be any positive integer.
      end_year = start.year + count - 1 when count - 1 < end_year - start.year
    }

    if let deadline = rule.until {
      guard let limit = timezone.to_local(UTC, deadline) else {
        return Err(InvalidRule)
      }
      end_year = smaller(end_year, limit.year + 1)
    }

    let reach = smaller(first_year - 1, end_year - 2)
    for year in range(if reach > start.year { reach } else { start.year + 1 }, end_year + 1) {
      let at = utc_of(in_year(rule, start, year)?)? - from_offset
      instants += [at] when at <= (rule.until ?? at)
    }
  }

  Ok([Onset(at:, from_offset:, to_offset:) for at in instants])
}

## The index of the component that defines each TZID, or -1 for a TZID defined more
## than once. Read them once to resolve many zones of one calendar.
export pure definitions(source: calendar.Calendar) -> Result[Map[Int], ZoneError] {
  var found: Map[Int] = {}
  var index = -1
  for component in source.components {
    index += 1
    if component.depth == 1 and component.name.upper() == "VTIMEZONE" {
      let tzid = content.decode_text(needed(component, "TZID")?.value) ?? ""
      found[tzid] = if tzid in found { -1 } else { index }
    }
  }

  Ok(found)
}

pure year_start(year: Int) -> Result[Int, ZoneError] {
  utc_of(
    {
      year,
      month: 1,
      day: 1,
      hour: 0,
      minute: 0,
      second: 0,
    },
  )
}

## Resolve the VTIMEZONE a TZID names for a window of UTC years.
## Before its first onset a zone uses that onset's TZOFFSETFROM.
export pure resolve(source: calendar.Calendar, tzid: Str, first_year: Int, last_year: Int) -> Result[Zone, ZoneError] {
  resolve_defined(source, definitions(source)?, tzid, first_year, last_year)
}

## `resolve` with the `definitions` of the calendar already read.
export pure resolve_defined(
  source: calendar.Calendar,
  defined: Map[Int],
  tzid: Str,
  first_year: Int,
  last_year: Int,
) -> Result[Zone, ZoneError] {
  return Err(InvalidWindow) when first_year < 2 or last_year > 9997 or last_year < first_year
  return Err(InvalidWindow) when last_year - first_year >= MAX_WINDOW_YEARS
  return Err(MissingZone(tzid)) when tzid not in defined
  let index = defined[tzid]
  return Err(RepeatedZone(tzid)) when index < 0
  var onsets: List[Onset] = []
  for position in range(index + 1, source.components.len()) {
    let component = source.components[position]
    break when component.depth < 2
    let name = component.name.upper()
    return Err(InvalidZone) when component.depth != 2 or name not in ["STANDARD", "DAYLIGHT"]
    onsets += onsets_of(component, first_year, last_year)?
  }

  return Err(InvalidZone) when onsets.is_empty()
  onsets = onsets |> sort-by .at
  # A change just outside the window still shapes local times just inside it.
  let from = year_start(first_year)? - 2 * 86400
  let to = year_start(last_year + 1)? + 2 * 86400
  let initial_offset = onsets[0].from_offset
  var current = initial_offset
  var opening = initial_offset
  var transitions: List[timezone.Transition] = []
  var previous = null
  for onset in onsets {
    # The same onset may be named by DTSTART, RDATE and RRULE at once.
    continue when onset.at == previous and onset.to_offset == current

    break when onset.at > to
    return Err(InconsistentOffsets) when onset.at == previous
    return Err(InconsistentOffsets) when onset.at >= from and onset.from_offset != current
    if onset.at < from {
      opening = onset.to_offset
    } else if onset.to_offset != current {
      return Err(TooManyTransitions) when transitions.len() >= timezone.MAX_TRANSITIONS
      transitions += [{at: onset.at, from_offset: current, to_offset: onset.to_offset}]
    }

    current = onset.to_offset
    previous = onset.at
  }

  let rules = timezone.Timezone(initial_offset: opening, transitions:)
  Ok({tzid, first_year, last_year, rules})
}

pure in_window(zone: Zone, seconds: Int) -> Result[Int, ZoneError] {
  return Err(OutsideWindow) when seconds < year_start(zone.first_year)?
  return Err(OutsideWindow) when seconds >= year_start(zone.last_year + 1)?
  Ok(seconds)
}

## Convert a local time to its UTC instant.
## A time skipped by a forward change uses the offset before it, and a repeated
## time is its first occurrence, as RFC 5545 section 3.3.5 requires.
export pure instant(zone: Zone, local: timezone.DateTime) -> Result[Int, ZoneError] {
  match timezone.utc_from_local(zone.rules, local) {
    Ok(seconds) => in_window(zone, seconds)
    Err(error) => Err(Civil(error))
  }
}

## Convert a UTC instant to the zone's local time.
export pure local(zone: Zone, utc: Int) -> Result[timezone.DateTime, ZoneError] {
  match timezone.to_local(zone.rules, in_window(zone, utc)?) {
    Ok(value) => Ok(value)
    Err(error) => Err(Civil(error))
  }
}

# Add exact seconds to civil fields that have no offset changes.
pure add_seconds(value: timezone.DateTime, seconds: Int) -> Result[timezone.DateTime, ZoneError] {
  match timezone.to_local(UTC, utc_of(value)? + seconds) {
    Ok(result) => Ok(result)
    Err(error) => Err(Civil(error))
  }
}

pure zone_for(source: calendar.Calendar, tzid: Str, civil: timezone.DateTime) -> Result[Zone, ZoneError] {
  resolve(source, tzid, civil.year - 1, civil.year + 1)
}

## The UTC instant of a UTC or zoned time, or null for floating and DATE values,
## which name no instant.
export pure time_instant(source: calendar.Calendar, value: values.Time) -> Result[Int?, ZoneError] {
  match value.form {
    values.Utc => Ok(utc_of(value.civil)?)
    values.Zoned(tzid) => Ok(instant(zone_for(source, tzid, value.civil)?, value.civil)?)
    else => Ok(null)
  }
}

# Where a duration ends: weeks and days move the local date, and hours, minutes
# and seconds are then exact elapsed time. The instant is null for floating
# times and dates.
type Finish = {civil: timezone.DateTime, instant: Int?}

pure after(source: calendar.Calendar, start: values.Time, span: values.Span) -> Result[Finish, ZoneError] {
  let sign = if span.negative { -1 } else { 1 }
  let days = span.weeks * 7 + span.days
  return Err(Civil(timezone.OutOfRange)) when days > 4000000
  let moved = shifted(start.civil, sign * days)?
  let seconds = sign * (span.hours * 3600 + span.minutes * 60 + span.seconds)
  match start.form {
    values.Zoned(tzid) => {
      let zone = zone_for(source, tzid, moved)?
      let at = in_window(zone, instant(zone, moved)? + seconds)?
      # Keep a local date and time that the zone skips as the event states it.
      Ok({civil: if seconds == 0 { moved } else { local(zone, at)? }, instant: at})
    }
    values.Utc => {
      let civil = add_seconds(moved, seconds)?
      Ok({civil, instant: utc_of(civil)?})
    }
    else => Ok({civil: add_seconds(moved, seconds)?, instant: null})
  }
}

## The end of an event in the form of its DTSTART, or DTEND as written.
## Without either end property a DATE event lasts one day and any other event
## ends when it starts. A local time that a backward change repeats does not say
## which occurrence it is; `event_instants` does.
export pure event_end(source: calendar.Calendar, event: calendar.Event) -> Result[values.Time, ZoneError] {
  guard let start = event.start else {
    return Err(MissingStart)
  }
  match event.end {
    calendar.At(finish) => Ok(finish)
    calendar.Implicit => {
      return Ok(start) unless start.form is .DateOnly
      Ok({...start, civil: shifted(start.civil, 1)?})
    }
    calendar.Lasting(span) => Ok({...start, civil: after(source, start, span)?.civil})
  }
}

## The UTC instants an event starts and ends at, or null when its times are
## floating or dates. A DTEND at or before DTSTART is refused.
export pure event_instants(source: calendar.Calendar, event: calendar.Event) -> Result[Instants?, ZoneError] {
  guard let start = event.start else {
    return Err(MissingStart)
  }
  guard let begins = time_instant(source, start)? else {
    return Ok(null)
  }
  match event.end {
    calendar.Implicit => Ok({start: begins, end: begins})
    calendar.At(finish) => {
      guard let ends = time_instant(source, finish)? else {
        return Err(EndNotAfterStart)
      }
      return Err(EndNotAfterStart) when ends <= begins
      Ok({start: begins, end: ends})
    }
    calendar.Lasting(span) => {
      guard let ends = after(source, start, span)?.instant else {
        return Ok(null)
      }
      Ok({start: begins, end: ends})
    }
  }
}

## Name a zone error, with its TZID or property where it has one, for diagnostics.
export pure describe(error: ZoneError) -> Str {
  match error {
    MissingZone(tzid) => "missing-zone:" + tzid
    RepeatedZone(tzid) => "repeated-zone:" + tzid
    InvalidZone => "invalid-zone"
    InvalidRule => "invalid-rule"
    UnsupportedRule => "unsupported-rule"
    UnsyncedStart => "unsynced-start"
    InconsistentOffsets => "inconsistent-offsets"
    InvalidWindow => "invalid-window"
    OutsideWindow => "outside-window"
    TooManyTransitions => "too-many-transitions"
    MissingStart => "missing-start"
    EndNotAfterStart => "end-not-after-start"
    Property(cause) => calendar.describe(cause)
    Civil(_) => "out-of-range"
  }
}
