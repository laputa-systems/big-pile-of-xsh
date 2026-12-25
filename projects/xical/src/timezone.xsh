##! Explicit-transition timezones and bounded Gregorian civil arithmetic.
##! Timezones are supplied as explicit offset transitions; no host clock, host
##! timezone database or ambient zone lookup is consulted.

## Timezone input was malformed or outside the supported bounds.
export enum TimezoneError {
    InvalidOffset,
    TooManyTransitions,
    InvalidTransition,
    InvalidDateTime,
    OutOfRange,
    UnresolvedLocal,
}

## A civil Gregorian date and time without an offset.
export type DateTime = {
  year: Int,
  month: Int,
  day: Int,
  hour: Int,
  minute: Int,
  second: Int,
}

## One explicit offset change at a UTC instant.
export type Transition = {at: Int, from_offset: Int, to_offset: Int}

## A synthetic timezone: initial offset plus ordered explicit transitions.
export type Timezone = {initial_offset: Int, transitions: List[Transition]}

## Maximum explicit transitions accepted in one timezone. A zone resolved for 31 years has
## up to 92 in tzdata 2026f, for Asia/Gaza.
export const MAX_TRANSITIONS = 128

## Minimum supported UTC instant in seconds since the Unix epoch.
export const MIN_UTC = -62135596800

## Maximum supported UTC instant in seconds since the Unix epoch.
export const MAX_UTC = 253402300799

## A Gregorian date without a time of day.
export type Date = {year: Int, month: Int, day: Int}

pure is_leap(year: Int) -> Bool {
  (year % 4 == 0 and year % 100 != 0) or year % 400 == 0
}

pure days_in_month(year: Int, month: Int) -> Int {
  if month == 2 {
    return 29 when is_leap(year)
    return 28
  }

  return 30 when month == 4 or month == 6 or month == 9 or month == 11
  31
}

## Whether the civil fields form a valid Gregorian date and time before zone resolution.
export pure valid_date_time(dt: DateTime) -> Bool {
  return false when dt.year < 1 or dt.year > 9999
  return false when dt.month < 1 or dt.month > 12
  return false when dt.day < 1 or dt.day > days_in_month(dt.year, dt.month)
  return false when dt.hour < 0 or dt.hour > 23
  return false when dt.minute < 0 or dt.minute > 59
  return false when dt.second < 0 or dt.second > 59
  true
}

pure days_from_civil(year: Int, month: Int, day: Int) -> Int {
  let y = if month <= 2 { year - 1 } else { year }
  let era = y / 400
  let yoe = y - era * 400
  let shifted = if month > 2 { month - 3 } else { month + 9 }
  let doy = (153 * shifted + 2) / 5 + day - 1
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
  era * 146097 + doe - 719468
}

pure civil_from_days(days: Int) -> Date {
  let z = days + 719468
  let era = z / 146097
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y = yoe + era * 400
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let day = doy - (153 * mp + 2) / 5 + 1
  let month = if mp < 10 { mp + 3 } else { mp - 9 }
  let year = if month <= 2 { y + 1 } else { y }
  {year: year, month: month, day: day}
}

pure raw_days(dt: DateTime) -> Int {
  days_from_civil(dt.year, dt.month, dt.day)
}

pure seconds_of_day(hour: Int, minute: Int, second: Int) -> Int {
  hour * 3600 + minute * 60 + second
}

pure raw_seconds(dt: DateTime) -> Int {
  raw_days(dt) * 86400 + seconds_of_day(dt.hour, dt.minute, dt.second)
}

pure floor_div(value: Int, divisor: Int) -> Int {
  let quotient = value / divisor
  return quotient - 1 when value % divisor < 0
  quotient
}

pure seconds_to_local(seconds: Int) -> DateTime {
  let days = floor_div(seconds, 86400)
  let rem = seconds - days * 86400
  let date = civil_from_days(days)
  let hour = rem / 3600
  let minute = rem % 3600 / 60
  let second = rem % 60
  {
    year: date.year,
    month: date.month,
    day: date.day,
    hour: hour,
    minute: minute,
    second: second,
  }
}

pure valid_offset(offset: Int) -> Bool {
  offset > -86400 and offset < 86400
}

pure offset_unchecked(zone: Timezone, utc: Int) -> Int {
  var offset = zone.initial_offset
  for transition in zone.transitions {
    break when utc < transition.at
    offset = transition.to_offset
  }

  offset
}

## Validate a timezone and return it unchanged.
export pure validate(zone: Timezone) -> Result[Timezone, TimezoneError] {
  return Err(TooManyTransitions) when zone.transitions.len() > MAX_TRANSITIONS
  return Err(InvalidOffset) unless valid_offset(zone.initial_offset)
  var current = zone.initial_offset
  var previous_at = MIN_UTC - 1
  for transition in zone.transitions {
    return Err(InvalidTransition) when transition.at < MIN_UTC or transition.at > MAX_UTC
    return Err(InvalidOffset) unless valid_offset(transition.from_offset)
    return Err(InvalidOffset) unless valid_offset(transition.to_offset)
    return Err(InvalidTransition) when transition.from_offset != current
    return Err(InvalidTransition) when transition.from_offset == transition.to_offset
    return Err(InvalidTransition) when transition.at <= previous_at
    previous_at = transition.at
    current = transition.to_offset
  }

  Ok(zone)
}

## Return the UTC offset active at a UTC instant in seconds.
export pure offset_at(zone: Timezone, utc: Int) -> Result[Int, TimezoneError] {
  let checked = validate(zone)?
  return Err(OutOfRange) when utc < MIN_UTC or utc > MAX_UTC
  Ok(offset_unchecked(checked, utc))
}

## Interpret valid civil fields as UTC and return seconds since the Unix epoch.
export pure utc_seconds(dt: DateTime) -> Result[Int, TimezoneError] {
  return Err(InvalidDateTime) unless valid_date_time(dt)
  let seconds = raw_seconds(dt)
  return Err(OutOfRange) when seconds < MIN_UTC or seconds > MAX_UTC
  Ok(seconds)
}

## Convert a UTC instant to local civil time using the explicit transitions.
export pure to_local(zone: Timezone, utc: Int) -> Result[DateTime, TimezoneError] {
  let checked = validate(zone)?
  return Err(OutOfRange) when utc < MIN_UTC or utc > MAX_UTC
  let local_seconds = utc + offset_unchecked(checked, utc)
  let local = seconds_to_local(local_seconds)
  return Err(OutOfRange) when local.year < 1 or local.year > 9999
  Ok(local)
}

## Add a bounded day offset to a civil date-time, preserving its time of day.
export pure add_days(dt: DateTime, days: Int) -> Result[DateTime, TimezoneError] {
  return Err(InvalidDateTime) unless valid_date_time(dt)
  return Err(OutOfRange) when days < -4000000 or days > 4000000
  let total = raw_days(dt) + days
  let date = civil_from_days(total)
  return Err(OutOfRange) when date.year < 1 or date.year > 9999
  Ok({
    year: date.year,
    month: date.month,
    day: date.day,
    hour: dt.hour,
    minute: dt.minute,
    second: dt.second,
  })
}

## Return the weekday for a civil date with Monday = 0 through Sunday = 6.
export pure weekday(dt: DateTime) -> Result[Int, TimezoneError] {
  return Err(InvalidDateTime) unless valid_date_time(dt)
  var value = (raw_days(dt) + 3) % 7
  if value < 0 {
    value = value + 7
  }

  Ok(value)
}

## Resolve local civil time to a UTC instant using explicit transitions.
## A nonexistent local time in a forward gap uses the offset before the gap;
## an ambiguous local time in a backward fold resolves to its first occurrence.
export pure utc_from_local(zone: Timezone, local: DateTime) -> Result[Int, TimezoneError] {
  let checked = validate(zone)?
  return Err(InvalidDateTime) unless valid_date_time(local)
  let wall = raw_seconds(local)
  var segment = 0
  var offset = checked.initial_offset
  let candidates = collect {
    while segment <= checked.transitions.len() {
      let start = if segment == 0 { MIN_UTC } else { checked.transitions[segment - 1].at }
      let unbounded_end = segment == checked.transitions.len()
      let end = if unbounded_end { MAX_UTC } else { checked.transitions[segment].at }
      let candidate = wall - offset
      let before_end = unbounded_end or candidate < end
      if candidate >= start and before_end and candidate >= MIN_UTC and candidate <= MAX_UTC {
        yield candidate
      }

      if ! unbounded_end {
        offset = checked.transitions[segment].to_offset
      }

      segment += 1
    }
  }

  return Ok(candidates[0]) when candidates.len() == 1

  if candidates.len() > 1 {
    var earliest = candidates[0]
    for candidate in candidates {
      if candidate < earliest {
        earliest = candidate
      }
    }

    return Ok(earliest)
  }

  for transition in checked.transitions {
    if transition.to_offset > transition.from_offset {
      let gap_start = transition.at + transition.from_offset
      let gap_end = transition.at + transition.to_offset
      if wall >= gap_start and wall < gap_end {
        let candidate = wall - transition.from_offset
        return Err(OutOfRange) when candidate < MIN_UTC or candidate > MAX_UTC
        return Ok(candidate)
      }
    }
  }

  let initial_candidate = wall - checked.initial_offset
  let final_offset = offset_unchecked(checked, MAX_UTC)
  let final_candidate = wall - final_offset
  return Err(OutOfRange) when initial_candidate < MIN_UTC or final_candidate > MAX_UTC
  Err(UnresolvedLocal)
}

## Count the days from 1970-01-01 to a valid date.
export pure day_number(year: Int, month: Int, day: Int) -> Int {
  days_from_civil(year, month, day)
}

## The date a number of days after 1970-01-01, from the year 0 on.
export pure civil_day(days: Int) -> Date {
  civil_from_days(days)
}

## The number of days in a month from 1 to 12.
export pure month_length(year: Int, month: Int) -> Int {
  days_in_month(year, month)
}
