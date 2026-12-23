##! The occurrences of a calendar's events within a window of UTC time.
##! RRULE, RDATE, EXDATE, RECURRENCE-ID and cancelled instances are applied, and
##! named zones come from the calendar's own VTIMEZONE components.

use calendar
use content
use rules
use timezone
use values
use zones

## Why one event could not be expanded.
export enum Fault {
    MissingStart,
    EndNotAfterStart,
    TooLong,
    UnsyncedStart,
    RepeatedEvent,
    RepeatedOverride,
    MismatchedType(Str),
    UnsupportedProperty(Str),
    Rule(rules.RuleError),
    Property(calendar.CalendarError),
}

## Why a calendar could not be expanded. `Event` names the UID.
export enum OccurrenceError {
    InvalidWindow,
    InvalidLimit,
    TooManyOccurrences,
    TooManyPeriods,
    ZoneSpan(Str),
    CloseChanges(Str),
    Zone(zones.ZoneError),
    Event(Str, Fault),
}

## One occurrence of the VEVENT at index `component`.
## `start` and `end` are UTC seconds. DATE and floating times name no instant and
## are counted as if they were UTC. `wall` is the start as DTSTART would state it, in
## DTSTART's zone, its date and time counted as if it were UTC.
export type Occurrence = {component: Int, start: Int, end: Int, wall: Int}

## Occurrences returned at most when the caller gives no limit.
export const DEFAULT_LIMIT = 10000

## Largest limit a caller may give.
export const MAX_LIMIT = 100000

## Days, weeks, months or years examined at most in one call, for all events.
export const MAX_PERIODS = 200000

## Longest event in days.
export const MAX_DAYS = 3660

## Widest span of years between a zoned time in a calendar and the window.
export const MAX_ZONE_YEARS = 248

const DAY = 86400

# Periods examined in one call.
const BATCH = 64

# Later than any time of a clock.
const NEVER = 1000000000000000

# One VEVENT with its times read. `days` move the local date and `seconds` are
# then elapsed time. `original` is RECURRENCE-ID.
type Plan = {
  component: Int,
  uid: Str,
  start: values.Time,
  finish: values.Time?,
  days: Int,
  seconds: Int,
  rule: rules.Rule?,
  added: List[values.Time],
  removed: List[values.Time],
  original: values.Time?,
  cancelled: Bool,
}

# A zone's changes, with every local time counted as if it were UTC. `offsets[k]`
# applies before `limits[k]`, and the last offset after every limit. The local times
# from `gaps[k]` up to `limits[k]` do not exist; at a backward change the two are equal.
# `changes[k]` is the UTC instant of the change.
type Clock = {limits: List[Int], gaps: List[Int], offsets: List[Int], changes: List[Int]}

type Years = {first: Int, last: Int}

type Expansion = {found: List[Occurrence], periods: Int}

const PLAIN = Clock(limits: [], gaps: [], offsets: [0], changes: [])

pure floor_div(value: Int, divisor: Int) -> Int {
  let quotient = value / divisor
  if value % divisor < 0 { quotient - 1 } else { quotient }
}

pure wall_of(civil: timezone.DateTime) -> Int {
  timezone.day_number(civil.year, civil.month, civil.day) * DAY + civil.hour * 3600 + civil.minute * 60 + civil.second
}

pure zone_name(value: values.Time) -> Str {
  if let .Zoned(tzid) = value.form {
    tzid
  } else {
    ""
  }
}

pure same_type(left: values.Time, right: values.Time) -> Bool {
  return false when left.form is .DateOnly != (right.form is .DateOnly)
  left.form is .Floating == (right.form is .Floating)
}

pure lone(component: calendar.Component, name: Str) -> Result[content.ParameterizedLine?, Fault] {
  match calendar.property(component, name) {
    Ok(line) => Ok(line)
    Err(error) => Err(Property(error))
  }
}

pure time_of(line: content.ParameterizedLine, name: Str) -> Result[values.Time, Fault] {
  match values.parse_time(line) {
    Ok(value) => Ok(value)
    Err(error) => {
      return Err(UnsupportedProperty(name)) when error is .UnsupportedValueType
      Err(Property(.Value(name, error)))
    }
  }
}

pure listed_times(component: calendar.Component, name: Str, start: values.Time) -> Result[List[values.Time], Fault] {
  let found: List[values.Time] = collect {
    for line in component.properties {
      continue when line.name.upper() != name
      for value in line.value.split(",") {
        let time = time_of({...line, value}, name)?
        return Err(MismatchedType(name)) unless same_type(time, start)
        yield time
      }
    }
  }

  Ok(found)
}

pure plan_of(index: Int, component: calendar.Component, event: calendar.Event) -> Result[Plan, Fault] {
  guard let start = event.start else {
    return Err(MissingStart)
  }
  for line in component.properties {
    return Err(UnsupportedProperty("EXRULE")) when line.name.upper() == "EXRULE"
  }

  var rule: rules.Rule? = null
  if let line = lone(component, "RRULE")? {
    match rules.parse(line.value, start) {
      Ok(value) => rule = value
      Err(error) => return Err(Rule(error))
    }
  }

  let added = listed_times(component, "RDATE", start)?
  let removed = listed_times(component, "EXDATE", start)?
  var original: values.Time? = null
  if let line = lone(component, "RECURRENCE-ID")? {
    for parameter in line.parameters {
      return Err(UnsupportedProperty("RECURRENCE-ID;RANGE")) when parameter.name.upper() == "RANGE"
    }

    # An override is one instance, so it cannot have a recurrence set of its own.
    return Err(UnsupportedProperty("RECURRENCE-ID with RRULE")) when rule != null
    return Err(UnsupportedProperty("RECURRENCE-ID with RDATE")) unless added.is_empty()
    original = time_of(line, "RECURRENCE-ID")?
  }

  var days = 0
  var seconds = 0
  var finish: values.Time? = null
  match event.end {
    calendar.Implicit => days = if start.form is .DateOnly { 1 } else { 0 }
    calendar.At(value) => finish = value
    calendar.Lasting(span) => {
      days = span.weeks * 7 + span.days
      seconds = span.hours * 3600 + span.minutes * 60 + span.seconds
    }
  }

  let status = lone(component, "STATUS")?
  let cancelled = status != null and status.value.upper() == "CANCELLED"
  Ok({
    component: index,
    uid: event.uid,
    start,
    finish,
    days,
    seconds,
    rule,
    added,
    removed,
    original,
    cancelled,
  })
}

pure plans_of(source: calendar.Calendar) -> Result[List[Plan], OccurrenceError] {
  guard let method = calendar.property(source.components[0], "METHOD") else { |error|
    return Err(Event("", .Property(error)))
  }
  let found: List[Plan] = collect {
    for index in range(source.components.len()) {
      let component = source.components[index]
      continue when component.name.upper() != "VEVENT"
      guard let event = calendar.event(component, method: method != null) else { |error|
        return Err(Event("", .Property(error)))
      }
      match plan_of(index, component, event) {
        Ok(plan) => yield plan
        Err(fault) => return Err(Event(event.uid, fault))
      }
    }
  }

  Ok(found)
}

# The years each zone is needed for, from the first to the last time that names it.
pure zone_years(plans: List[Plan]) -> Map[Years] {
  var spans: Map[Years] = {}
  for plan in plans {
    let ends = if let finish = plan.finish { [finish] } else { [] }
    let originals = if let original = plan.original { [original] } else { [] }
    # An RDATE is also stated in DTSTART's zone.
    let home = zone_name(plan.start)
    let named = [
      {tzid: zone_name(value), year: value.civil.year}
      for value in [plan.start, @ends, @originals, @plan.added, @plan.removed]
    ]
    for {tzid, year} in [@named, @[{tzid: home, year: value.civil.year} for value in plan.added]] {
      continue when tzid.is_empty()
      if tzid not in spans {
        spans[tzid] = Years(first: year, last: year)
      } else {
        let span = spans[tzid]
        if year < span.first { spans[tzid] = Years(first: year, last: span.last) }
        if year > span.last { spans[tzid] = Years(first: span.first, last: year) }
      }
    }
  }

  spans
}

# Join the zone's changes over consecutive resolved windows.
pure clock_of(
  source: calendar.Calendar,
  definitions: Map[Int],
  tzid: Str,
  first: Int,
  last: Int,
) -> Result[Clock, OccurrenceError] {
  return Err(ZoneSpan(tzid)) when first < 2 or last > 9997 or last - first >= MAX_ZONE_YEARS
  var limits = []
  var gaps = []
  var offsets = []
  var changes = []
  var previous = timezone.MIN_UTC
  var year = first
  while year <= last {
    let end = if year + zones.MAX_WINDOW_YEARS - 1 < last { year + zones.MAX_WINDOW_YEARS - 1 } else { last }
    guard let zone = zones.resolve_defined(source, definitions, tzid, year, end) else { |error|
      return Err(Zone(error))
    }
    offsets += [zone.rules.initial_offset] when offsets.is_empty()
    for change in zone.rules.transitions {
      # A change near the edge of a window is in both windows.
      continue when change.at <= previous
      return Err(CloseChanges(tzid)) when change.at - previous < 2 * DAY
      previous = change.at
      changes += [change.at]
      gaps += [change.at + change.from_offset]
      let widest = if change.to_offset > change.from_offset { change.to_offset } else { change.from_offset }
      limits += [change.at + widest]
      offsets += [change.to_offset]
    }

    year = end + 1
  }

  Ok({limits, gaps, offsets, changes})
}

pure segment(limits: List[Int], wall: Int) -> Int {
  var low = 0
  var high = limits.len()
  while low < high {
    let middle = (low + high) / 2
    if wall < limits[middle] { high = middle } else { low = middle + 1 }
  }

  low
}

# A skipped time uses the offset before the gap and a repeated one is its first
# occurrence, as RFC 5545 section 3.3.5 requires.
pure instant(clock: Clock, wall: Int) -> Int {
  wall - clock.offsets[segment(clock.limits, wall)]
}

pure instant_of(clocks: Map[Clock], value: values.Time) -> Int {
  let wall = wall_of(value.civil)
  let tzid = zone_name(value)
  if tzid.is_empty() { wall } else { instant(clocks[tzid], wall) }
}

pure overlaps(start: Int, end: Int, from: Int, to: Int) -> Bool {
  start < to and (end > from or (start == end and start >= from))
}

# Rule instances that overlap the window, with a time a zone skips left out and not
# counted, as RFC 5545 section 3.3.10 requires.
pure rule_occurrences(
  plan: Plan,
  rule: rules.Rule,
  clock: Clock,
  from: Int,
  to: Int,
  room: Int,
  budget: Int,
) -> Result[Expansion, OccurrenceError] {
  let civil = plan.start.civil
  let start = wall_of(civil)
  let time_of_day = start - floor_div(start, DAY) * DAY
  let start_day = (start - time_of_day) / DAY
  let first = rules.period_of(rule, start_day)
  let begun = segment(clock.limits, start)
  let skipped = begun < clock.gaps.len() and start >= clock.gaps[begun]
  if skipped or start_day not in rules.selected_days(rule, first, 1, civil) {
    return Err(Event(plan.uid, .UnsyncedStart))
  }

  var stop = to
  if let limit = rule.until {
    let last = wall_of(limit.civil)
    return Err(Event(plan.uid, .Rule(.InvalidRule("UNTIL")))) when last < start - clock.offsets[begun]
    stop = last + 1 when last < stop
  }

  var period = first
  let reach = floor_div(from - plan.seconds, DAY) - plan.days - 1
  if rule.count == 0 and reach > start_day {
    # Without COUNT nothing before the window matters.
    period = first + (rules.period_of(rule, reach) - first) / rule.interval * rule.interval
  }

  let final_period = rules.period_of(rule, floor_div(stop, DAY) + 1)
  let {count, interval, ..} = rule
  let {days, seconds, component, ..} = plan
  # The clock at `wall`: its offset, and where the next change begins and takes over.
  var at = begun
  var offset = clock.offsets[at]
  var limit = clock.limits.get(at) ?? NEVER
  var gap = clock.gaps.get(at) ?? NEVER
  var counted = 0
  var kept = 0
  var periods = 0
  var open = true
  let found = collect {
    while open and period <= final_period {
      # Each batch is one call, so a rule with COUNT may look past its end.
      let left = (final_period - period) / interval + 1
      let batch = if left < BATCH { left } else { BATCH }
      periods += batch
      return Err(TooManyPeriods) when periods > budget
      for day in rules.selected_days(rule, period, batch, civil) {
        continue when day < start_day
        let wall = day * DAY + time_of_day
        while wall >= limit {
          at += 1
          offset = clock.offsets[at]
          limit = clock.limits.get(at) ?? NEVER
          gap = clock.gaps.get(at) ?? NEVER
        }

        continue when wall >= gap
        let begins = wall - offset
        counted += 1
        if begins >= stop or (count > 0 and counted > count) {
          open = false
          break
        }

        let ends = if days == 0 { begins + seconds } else { instant(clock, wall + days * DAY) + seconds }
        # The rule only gives times before the end of the window.
        if ends > from or (ends == begins and begins >= from) {
          kept += 1
          return Err(TooManyOccurrences) when kept > room
          yield Occurrence(component:, start: begins, end: ends, wall:)
        }
      }

      period += batch * interval
    }
  }
  Ok({found, periods})
}

# Read DTEND into the plan as the exact time the event lasts, or as days for dates.
pure with_length(plan: Plan, clocks: Map[Clock]) -> Result[Plan, OccurrenceError] {
  var days = plan.days
  var seconds = plan.seconds
  if let finish = plan.finish {
    let length = instant_of(clocks, finish) - instant_of(clocks, plan.start)
    return Err(Event(plan.uid, .EndNotAfterStart)) when length <= 0
    if plan.start.form is .DateOnly { days = length / DAY } else { seconds = length }
  }

  return Err(Event(plan.uid, .TooLong)) when days * DAY + seconds > MAX_DAYS * DAY
  Ok({...plan, days, seconds})
}

pure one_occurrence(plan: Plan, clocks: Map[Clock], value: values.Time) -> Occurrence {
  let tzid = zone_name(value)
  let clock = if tzid.is_empty() { PLAIN } else { clocks[tzid] }
  let stated = wall_of(value.civil)
  let start = instant(clock, stated)
  # Days are counted in the zone of the value itself, so an RDATE in UTC has days of 24 hours.
  let end = if plan.days == 0 { start } else { instant(clock, stated + plan.days * DAY) }
  let home = zone_name(plan.start)
  let wall = if home == tzid {
    stated
  } else if home.is_empty() {
    start
  } else {
    let {offsets, changes, ..} = clocks[home]
    start + offsets[segment(changes, start)]
  }
  {component: plan.component, start, end: end + plan.seconds, wall}
}

pure clocks_of(source: calendar.Calendar, plans: List[Plan], to: Int) -> Result[Map[Clock], OccurrenceError] {
  let window_year = timezone.civil_day(floor_div(to, DAY)).year
  let spans = zone_years(plans)
  var clocks: Map[Clock] = {}
  return Ok(clocks) when spans.is_empty()
  guard let definitions = zones.definitions(source) else { |error|
    return Err(Zone(error))
  }
  for {key, value} in spans {
    let last = if window_year > value.last { window_year } else { value.last }
    clocks[key] = clock_of(source, definitions, key, value.first - 1, last + MAX_DAYS / 365 + 1)?
  }

  Ok(clocks)
}

# The original instants of each UID's overrides.
pure overridden(plans: List[Plan], clocks: Map[Clock]) -> Result[Map[List[Int]], OccurrenceError] {
  var moved: Map[List[Int]] = {}
  var masters: Map[values.Time] = {}
  for plan in plans {
    if plan.original == null {
      return Err(Event(plan.uid, .RepeatedEvent)) when plan.uid in masters
      masters[plan.uid] = plan.start
    }
  }

  for plan in plans {
    if let original = plan.original {
      if plan.uid in masters and ! same_type(original, masters[plan.uid]) {
        return Err(Event(plan.uid, .MismatchedType("RECURRENCE-ID")))
      }

      let at = instant_of(clocks, original)
      if plan.uid not in moved {
        moved[plan.uid] = [at]
      } else {
        return Err(Event(plan.uid, .RepeatedOverride)) when at in moved[plan.uid]
        moved[plan.uid] += [at]
      }
    }
  }

  Ok(moved)
}

## The occurrences of every VEVENT that overlap the UTC seconds from `from` up to
## but not including `to`, ordered by start and then by component.
##
## An occurrence overlaps when it starts before `to` and ends after `from`; one
## without a length must start in the window. A RECURRENCE-ID event replaces the
## instance it names, and cancelled events and instances are left out; a cancelled
## event is read but not expanded. An event that cannot be expanded exactly is an
## error that names it, and so is a result of more than `limit` occurrences.
export pure expand(
  source: calendar.Calendar,
  from: Int,
  to: Int,
  limit = DEFAULT_LIMIT,
) -> Result[List[Occurrence], OccurrenceError] {
  return Err(InvalidWindow) when from >= to or from < timezone.MIN_UTC or to > timezone.MAX_UTC
  return Err(InvalidLimit) when limit < 1 or limit > MAX_LIMIT
  return Err(Event("", .Property(.InvalidStructure))) when source.components.is_empty()
  let plans = plans_of(source)?
  let clocks = clocks_of(source, plans, to)?
  let moved = overridden(plans, clocks)?
  var found: List[Occurrence] = []
  var periods = 0
  for unmeasured in plans {
    let plan = with_length(unmeasured, clocks)?
    # Overrides of a cancelled event are plans of their own and stay.
    continue when plan.cancelled
    var hidden: Map[Int, Bool] = {[instant_of(clocks, value)]: true for value in plan.removed}
    if plan.original == null and plan.uid in moved {
      for at in moved[plan.uid] { hidden[at] = true }
    }

    var own: List[Occurrence] = []
    if let rule = plan.rule {
      let tzid = zone_name(plan.start)
      let clock = if tzid.is_empty() { PLAIN } else { clocks[tzid] }
      let expansion = rule_occurrences(
        plan,
        rule,
        clock,
        from,
        to,
        limit - found.len() + hidden.len(),
        MAX_PERIODS - periods,
      )?
      own = expansion.found
      periods += expansion.periods
    } else {
      own = [one_occurrence(plan, clocks, plan.start)] |> where overlaps(.start, .end, from, to) |> collect()
    }

    if ! plan.added.is_empty() {
      let extra = [one_occurrence(plan, clocks, value) for value in plan.added]
      let near = extra |> where overlaps(.start, .end, from, to) |> collect()
      own = own + near |> sort-by .start |> unique-by .start |> collect()
    }

    if ! hidden.is_empty() {
      own = own |> where .start not in hidden |> collect()
    }

    return Err(TooManyOccurrences) when found.len() + own.len() > limit
    found += own
  }

  # One event is in order already.
  return Ok(found) when plans.len() == 1
  Ok(found |> sort-by .start |> collect())
}

## The start of an occurrence in the zone of its event's DTSTART: a local time, or
## midnight of a date.
export pure wall_time(occurrence: Occurrence) -> timezone.DateTime {
  let days = floor_div(occurrence.wall, DAY)
  let rest = occurrence.wall - days * DAY
  let date = timezone.civil_day(days)
  {
    year: date.year,
    month: date.month,
    day: date.day,
    hour: rest / 3600,
    minute: rest % 3600 / 60,
    second: rest % 60,
  }
}

pure describe_fault(fault: Fault) -> Str {
  match fault {
    MissingStart => "missing-start"
    EndNotAfterStart => "end-not-after-start"
    TooLong => "too-long"
    UnsyncedStart => "unsynced-start"
    RepeatedEvent => "repeated-event"
    RepeatedOverride => "repeated-override"
    MismatchedType(name) => "mismatched-type:" + name
    UnsupportedProperty(name) => "unsupported-property:" + name
    Rule(error) => rules.describe(error)
    Property(error) => calendar.describe(error)
  }
}

## Name an error, with the event, zone or property it concerns, for diagnostics.
export pure describe(error: OccurrenceError) -> Str {
  match error {
    InvalidWindow => "invalid-window"
    InvalidLimit => "invalid-limit"
    TooManyOccurrences => "too-many-occurrences"
    TooManyPeriods => "too-many-periods"
    ZoneSpan(tzid) => "zone-span:" + tzid
    CloseChanges(tzid) => "close-changes:" + tzid
    Zone(cause) => zones.describe(cause)
    Event(uid, fault) => f"{describe_fault(fault)} in {uid}"
  }
}
