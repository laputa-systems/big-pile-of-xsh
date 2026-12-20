##! Bounded timezone-aware daily, weekly and monthly recurrence expansion.

use timezone

## Recurrence input or expansion was invalid or outside supported bounds.
export enum RecurrenceError {
    InvalidRule,
    UnsupportedRule,
    MissingCount,
    InvalidCount,
    InvalidInterval,
    UnsyncedStart,
    UnsatisfiableRule,
    TooLarge,
    Timezone(timezone.TimezoneError),
}

## Recurrence frequency supported by this bounded slice.
export enum Frequency { Daily, Weekly, Monthly }

## A validated daily, weekly or monthly recurrence rule.
export type Rule = {
  frequency: Frequency,
  interval: Int,
  count: Int,
  by_days: List[Int],
}

## One expanded occurrence: intended local wall time and resolved UTC instant.
export type Occurrence = {local: timezone.DateTime, utc: Int}

## Maximum occurrences accepted in one expansion.
export const MAX_COUNT = 1024

## Maximum interval accepted in one rule.
export const MAX_INTERVAL = 1024

## Maximum rule text accepted by `parse_rule`.
export const MAX_RULE_LENGTH = 1024

pure require_zone(zone: timezone.Timezone) -> Result[timezone.Timezone, RecurrenceError] {
  match timezone.validate(zone) {
    Ok(value) => Ok(value)
    Err(error) => Err(Timezone(error))
  }
}

pure require_weekday(dt: timezone.DateTime) -> Result[Int, RecurrenceError] {
  match timezone.weekday(dt) {
    Ok(value) => Ok(value)
    Err(error) => Err(Timezone(error))
  }
}

pure require_add_days(dt: timezone.DateTime, days: Int) -> Result[timezone.DateTime, RecurrenceError] {
  match timezone.add_days(dt, days) {
    Ok(value) => Ok(value)
    Err(error) => Err(Timezone(error))
  }
}

pure require_utc(zone: timezone.Timezone, local: timezone.DateTime) -> Result[Int, RecurrenceError] {
  match timezone.utc_from_local(zone, local) {
    Ok(value) => Ok(value)
    Err(error) => Err(Timezone(error))
  }
}

pure parse_count(text: Str) -> Result[Int, RecurrenceError] {
  if let Ok(value) = text.parse_int_decimal() {
    return Err(InvalidCount) when value <= 0 or value > MAX_COUNT
    return Ok(value)
  }

  Err(InvalidRule)
}

pure parse_interval(text: Str) -> Result[Int, RecurrenceError] {
  if let Ok(value) = text.parse_int_decimal() {
    return Err(InvalidInterval) when value <= 0 or value > MAX_INTERVAL
    return Ok(value)
  }

  Err(InvalidRule)
}

pure weekday_from_name(name: Str) -> Int? {
  return 0 when name == "MO"
  return 1 when name == "TU"
  return 2 when name == "WE"
  return 3 when name == "TH"
  return 4 when name == "FR"
  return 5 when name == "SA"
  return 6 when name == "SU"
  null
}

pure sorted_days(days: List[Int]) -> List[Int] {
  [day for day in range(7) if day in days]
}

## Parse a bounded RFC 5545 RRULE value for daily or weekly recurrence.
## COUNT is required so expansion is finite; unsupported rule parts are rejected.
export pure parse_rule(input: Str) -> Result[Rule, RecurrenceError] {
  return Err(TooLarge) when input.byte_len() > MAX_RULE_LENGTH
  return Err(InvalidRule) when input.is_empty()
  let parts = input.upper().split(";")
  var have_frequency = false
  var frequency = Daily
  var have_count = false
  var count = 0
  var have_interval = false
  var interval = 1
  var have_byday = false
  var by_days = []
  var have_wkst = false
  for part in parts {
    let equals = part.find("=") ?? -1
    return Err(InvalidRule) when equals <= 0 or equals + 1 >= part.byte_len()
    let key = part.byte_slice(0, equals)
    let value = part.byte_slice(equals + 1)
    if key == "FREQ" {
      return Err(InvalidRule) when have_frequency
      have_frequency = true
      if value == "DAILY" {
        frequency = Daily
      } else if value == "WEEKLY" {
        frequency = Weekly
      } else if value == "MONTHLY" {
        frequency = Monthly
      } else {
        return Err(UnsupportedRule)
      }
    } else if key == "COUNT" {
      return Err(InvalidRule) when have_count
      have_count = true
      count = parse_count(value)?
    } else if key == "INTERVAL" {
      return Err(InvalidRule) when have_interval
      have_interval = true
      interval = parse_interval(value)?
    } else if key == "BYDAY" {
      return Err(InvalidRule) when have_byday
      have_byday = true
      let tokens = value.split(",")
      for token in tokens {
        let day = weekday_from_name(token) ?? -1
        return Err(InvalidRule) when day < 0 or day in by_days
        by_days += [day]
      }
    } else if key == "WKST" {
      return Err(InvalidRule) when have_wkst
      have_wkst = true
      return Err(UnsupportedRule) when value != "MO"
    } else {
      return Err(UnsupportedRule)
    }
  }

  return Err(InvalidRule) unless have_frequency
  return Err(UnsupportedRule) when frequency == Monthly and ! by_days.is_empty()
  return Err(MissingCount) unless have_count
  Ok({
    frequency: frequency,
    interval: interval,
    count: count,
    by_days: sorted_days(by_days),
  })
}

pure validate_rule(rule: Rule) -> Result[Rule, RecurrenceError] {
  return Err(InvalidInterval) when rule.interval <= 0 or rule.interval > MAX_INTERVAL
  return Err(InvalidCount) when rule.count <= 0 or rule.count > MAX_COUNT
  return Err(UnsupportedRule) when rule.frequency == Monthly and ! rule.by_days.is_empty()
  var seen = []
  for day in rule.by_days {
    return Err(InvalidRule) when day < 0 or day > 6 or day in seen
    seen += [day]
  }

  Ok({
    frequency: rule.frequency,
    interval: rule.interval,
    count: rule.count,
    by_days: sorted_days(seen),
  })
}

pure is_leap_year(year: Int) -> Bool {
  (year % 4 == 0 and year % 100 != 0) or year % 400 == 0
}

pure month_length(year: Int, month: Int) -> Int {
  if month == 2 {
    return 29 when is_leap_year(year)
    return 28
  }

  return 30 when month == 4 or month == 6 or month == 9 or month == 11
  31
}

pure require_start(start: timezone.DateTime) -> Result[timezone.DateTime, RecurrenceError] {
  match timezone.utc_seconds(start) {
    Ok(_) => Ok(start)
    Err(error) => Err(Timezone(error))
  }
}

pure expand_daily(
  rule: Rule,
  start: timezone.DateTime,
  zone: timezone.Timezone,
) -> Result[List[Occurrence], RecurrenceError] {
  let start_weekday = require_weekday(start)?
  if ! rule.by_days.is_empty() {
    return Err(UnsyncedStart) when start_weekday not in rule.by_days
  }

  var occurrences: List[Occurrence] = []
  var step = 0
  var scanned = 0
  let scan_limit = rule.count * 8 + 8
  while occurrences.len() < rule.count and scanned < scan_limit {
    let local = require_add_days(start, step * rule.interval)?
    var keep = true
    if ! rule.by_days.is_empty() {
      let local_weekday = require_weekday(local)?
      keep = local_weekday in rule.by_days
    }

    if keep {
      let utc = require_utc(zone, local)?
      occurrences += [{local: local, utc: utc}]
    }

    step += 1
    scanned += 1
  }

  return Err(UnsatisfiableRule) when occurrences.len() < rule.count
  Ok(occurrences)
}

pure expand_weekly(
  rule: Rule,
  start: timezone.DateTime,
  zone: timezone.Timezone,
) -> Result[List[Occurrence], RecurrenceError] {
  let start_weekday = require_weekday(start)?
  let selected = if rule.by_days.is_empty() { [start_weekday] } else { rule.by_days }
  return Err(UnsyncedStart) when start_weekday not in selected
  let week_start = require_add_days(start, -start_weekday)?
  var occurrences: List[Occurrence] = []
  var week_index = 0
  while occurrences.len() < rule.count {
    let week_shift = week_index * rule.interval * 7
    for day in selected {
      if occurrences.len() < rule.count {
        let candidate_shift = week_shift + day
        if candidate_shift >= start_weekday {
          let local = require_add_days(week_start, candidate_shift)?
          let utc = require_utc(zone, local)?
          occurrences += [{local: local, utc: utc}]
        }
      }
    }

    week_index += 1
  }

  Ok(occurrences)
}

pure expand_monthly(
  rule: Rule,
  start: timezone.DateTime,
  zone: timezone.Timezone,
) -> Result[List[Occurrence], RecurrenceError] {
  let checked_start = require_start(start)?
  let month_index = (checked_start.year - 1) * 12 + (checked_start.month - 1)
  var occurrences: List[Occurrence] = []
  var step = 0
  var scanned = 0
  let scan_limit = rule.count * 16 + 16
  while occurrences.len() < rule.count and scanned < scan_limit {
    let index = month_index + step * rule.interval
    let year = index / 12 + 1
    return Err(Timezone(timezone.OutOfRange)) when year > 9999
    let month = index % 12 + 1
    if checked_start.day <= month_length(year, month) {
      let local = timezone.DateTime(
        year:,
        month:,
        day: checked_start.day,
        hour: checked_start.hour,
        minute: checked_start.minute,
        second: checked_start.second,
      )
      let utc = require_utc(zone, local)?
      occurrences += [{local: local, utc: utc}]
    }

    step += 1
    scanned += 1
  }

  return Err(UnsatisfiableRule) when occurrences.len() < rule.count
  Ok(occurrences)
}

## Expand a bounded daily, weekly or monthly rule with an explicit-transition timezone.
export pure expand(
  rule: Rule,
  start: timezone.DateTime,
  zone: timezone.Timezone,
) -> Result[List[Occurrence], RecurrenceError] {
  let checked_rule = validate_rule(rule)?
  let checked_zone = require_zone(zone)?
  let occurrences = if checked_rule.frequency == .Daily {
    expand_daily(checked_rule, start, checked_zone)?
  } else if checked_rule.frequency == .Weekly {
    expand_weekly(checked_rule, start, checked_zone)?
  } else {
    expand_monthly(checked_rule, start, checked_zone)?
  }

  var i = 1
  while i < occurrences.len() {
    return Err(UnsupportedRule) when occurrences[i].utc <= occurrences[i - 1].utc
    i += 1
  }

  Ok(occurrences)
}
