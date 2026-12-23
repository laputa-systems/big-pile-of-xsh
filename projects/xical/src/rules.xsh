##! RFC 5545 RRULE parsing and the days one period of a rule selects.
##! Days are counted from 1970-01-01, and weekdays from Monday = 0.

use content
use timezone
use values

## A rule was malformed, used a part this library does not expand, or gave a number
## above this library's limit for that part. Each carries the name of the rule part.
export enum RuleError { InvalidRule(Str), UnsupportedRule(Str), RuleLimit(Str) }

## Frequencies this library expands.
export enum Frequency { Daily, Weekly, Monthly, Yearly }

## A BYDAY entry: every such weekday when `ordinal` is 0, otherwise the nth from
## the start of the month or year, or from its end when negative.
export type ByDay = {ordinal: Int, weekday: Int}

## A validated rule. `count` is 0 when absent, and empty lists are absent parts.
## `week_offsets` are the BYDAY weekdays counted from the week start, ascending.
export type Rule = {
  frequency: Frequency,
  interval: Int,
  count: Int,
  until: values.Time?,
  week_start: Int,
  months: List[Int],
  month_days: List[Int],
  weekdays: List[ByDay],
  week_offsets: List[Int],
  positions: List[Int],
}

## Maximum rule text in octets.
export const MAX_RULE_LENGTH = 1024

## Largest INTERVAL accepted.
export const MAX_INTERVAL = 1024

## Largest COUNT accepted.
export const MAX_COUNT = 999999

const WEEKDAYS = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"]

const PARTS = ["FREQ", "INTERVAL", "COUNT", "UNTIL", "WKST", "BYMONTH", "BYMONTHDAY", "BYDAY", "BYSETPOS"]

const KNOWN_PARTS = ["BYSECOND", "BYMINUTE", "BYHOUR", "BYYEARDAY", "BYWEEKNO", "RSCALE", "SKIP"]

pure weekday_index(name: Str) -> Int {
  for index in range(7) {
    return index when WEEKDAYS[index] == name
  }

  -1
}

# An unsigned decimal without leading zeros, or -1. Every limit is below 1,000,000,
# which stands for all larger numbers.
pure natural(text: Str) -> Int {
  return 1000000 when rx"\A[1-9][0-9]{6,}\z".matches(text)
  return -1 unless rx"\A[0-9]{1,6}\z".matches(text)
  text.parse_int_decimal() ?? -1
}

# Distinct numbers from 1 to `limit`, or down to `-limit` where a sign is allowed.
# An absent part is empty text, which `split_parts` refuses in a rule.
pure numbers(name: Str, text: Str, limit: Int, signed: Bool) -> Result[List[Int], RuleError] {
  return Ok([]) when text.is_empty()
  var found = []
  for item in text.split(",") {
    let marked = signed and (item.starts_with("-") or item.starts_with("+"))
    let size = natural(if marked { item.byte_slice(1) } else { item })
    let value = if marked and item.starts_with("-") { -size } else { size }
    return Err(InvalidRule(name)) when size < 1 or size > limit or value in found
    found += [value]
  }

  Ok(found)
}

pure by_days(text: Str) -> Result[List[ByDay], RuleError] {
  return Ok([]) when text.is_empty()
  var found: List[ByDay] = []
  for item in text.split(",") {
    let split = item.byte_len() - 2
    return Err(InvalidRule("BYDAY")) when split < 0
    let weekday = weekday_index(item.byte_slice(split))
    let prefix = item.byte_slice(0, split)
    let ordinal = if prefix.is_empty() { 0 } else { numbers("BYDAY", prefix, 53, true)?[0] }
    let day = ByDay(ordinal:, weekday:)
    return Err(InvalidRule("BYDAY")) when weekday < 0 or day in found
    found += [day]
  }

  Ok(found)
}

pure split_parts(text: Str) -> Result[Map[Str], RuleError] {
  return Err(InvalidRule("RRULE")) when text.byte_len() > MAX_RULE_LENGTH
  var parts: Map[Str] = {}
  for part in text.upper().split(";") {
    let pair = part.split("=")
    return Err(InvalidRule("RRULE")) when pair.len() != 2 or pair[1].is_empty()
    return Err(InvalidRule(pair[0])) when pair[0] in parts
    return Err(UnsupportedRule(pair[0])) when pair[0] in KNOWN_PARTS
    return Err(InvalidRule("RRULE")) when pair[0] not in PARTS
    parts[pair[0]] = pair[1]
  }

  Ok(parts)
}

pure frequency_of(name: Str) -> Result[Frequency, RuleError] {
  match name {
    "DAILY" => Ok(Daily)
    "WEEKLY" => Ok(Weekly)
    "MONTHLY" => Ok(Monthly)
    "YEARLY" => Ok(Yearly)
    "SECONDLY" => Err(UnsupportedRule("FREQ"))
    "MINUTELY" => Err(UnsupportedRule("FREQ"))
    "HOURLY" => Err(UnsupportedRule("FREQ"))
    else => Err(InvalidRule("FREQ"))
  }
}

# UNTIL has the value type of DTSTART, and is UTC unless DTSTART is floating.
pure until_of(text: Str, start: values.Time) -> Result[values.Time, RuleError] {
  let dated = start.form is .DateOnly
  let parameters = if dated { [content.Parameter(name: "VALUE", values: ["DATE"])] } else { [] }
  guard let limit = values.parse_time(content.ParameterizedLine(name: "UNTIL", parameters:, value: text)) else {
    return Err(InvalidRule("UNTIL"))
  }
  return Err(InvalidRule("UNTIL")) when ! dated and limit.form is .Floating != (start.form is .Floating)
  Ok(limit)
}

## Parse the RRULE of an event that starts at `start`.
## Combinations RFC 5545 section 3.3.10 forbids are `InvalidRule`. BYMONTHDAY in a
## yearly rule without BYMONTH is `UnsupportedRule`, because the text can be read
## as every month or as DTSTART's month alone.
export pure parse(text: Str, start: values.Time) -> Result[Rule, RuleError] {
  let parts = split_parts(text)?
  let frequency = frequency_of(parts.get("FREQ") ?? "")?
  let interval = natural(parts.get("INTERVAL") ?? "1")
  return Err(InvalidRule("INTERVAL")) when interval < 1
  return Err(RuleLimit("INTERVAL")) when interval > MAX_INTERVAL
  return Err(InvalidRule("COUNT")) when "COUNT" in parts and "UNTIL" in parts
  var count = 0
  if let Ok(value) = parts.get("COUNT") {
    count = natural(value)
    return Err(InvalidRule("COUNT")) when count < 1
    return Err(RuleLimit("COUNT")) when count > MAX_COUNT
  }

  var deadline: values.Time? = null
  if let Ok(value) = parts.get("UNTIL") {
    deadline = until_of(value, start)?
  }

  let week_start = weekday_index(parts.get("WKST") ?? "MO")
  return Err(InvalidRule("WKST")) when week_start < 0
  let months = numbers("BYMONTH", parts.get("BYMONTH") ?? "", 12, false)?
  let month_days = numbers("BYMONTHDAY", parts.get("BYMONTHDAY") ?? "", 31, true)?
  let weekdays = by_days(parts.get("BYDAY") ?? "")?
  let positions = numbers("BYSETPOS", parts.get("BYSETPOS") ?? "", 366, true)?
  return Err(InvalidRule("BYMONTHDAY")) when frequency is .Weekly and ! month_days.is_empty()
  if frequency is .Daily or frequency is .Weekly {
    for day in weekdays {
      return Err(InvalidRule("BYDAY")) when day.ordinal != 0
    }
  }

  let named = [day.weekday for day in weekdays]
  let plain = months.is_empty() and month_days.is_empty() and weekdays.is_empty()
  return Err(InvalidRule("BYSETPOS")) when plain and ! positions.is_empty()
  if frequency is .Yearly and months.is_empty() and ! month_days.is_empty() {
    return Err(UnsupportedRule("BYMONTHDAY"))
  }

  Ok({
    frequency,
    interval,
    count,
    until: deadline,
    week_start,
    months,
    month_days,
    weekdays,
    week_offsets: [offset for offset in range(7) if (week_start + offset) % 7 in named],
    positions,
  })
}

pure weekday_of(day: Int) -> Int {
  let rest = (day + 3) % 7
  if rest < 0 { rest + 7 } else { rest }
}

pure in_month_days(rule: Rule, day: Int, length: Int) -> Bool {
  day in rule.month_days or day - length - 1 in rule.month_days
}

# The offsets from `first` of the weekdays a rule names in a month or year.
pure weekday_offsets(rule: Rule, first: Int, length: Int) -> List[Int] {
  let opening = weekday_of(first)
  let found: List[Int] = collect {
    for day in rule.weekdays {
      let earliest = (day.weekday - opening + 7) % 7
      if day.ordinal == 0 {
        for week in range((length - earliest + 6) / 7) { yield earliest + week * 7 }
      } else {
        let weeks = (length - 1 - earliest) / 7 + 1
        let week = if day.ordinal > 0 { day.ordinal - 1 } else { weeks + day.ordinal }
        yield earliest + week * 7 when week >= 0 and week < weeks
      }
    }
  }

  found
}

# Ascending and without repeats.
pure ordered(days: List[Int]) -> List[Int] {
  return days when days.len() < 2
  var last = days[0] - 1
  var sorted = true
  for day in days {
    if day <= last { sorted = false }
    last = day
  }

  return days when sorted
  let ranked = days |> sort
  last = ranked[0] - 1
  let found: List[Int] = collect {
    for day in ranked {
      yield day when day != last
      last = day
    }
  }

  found
}

# The days of one month, before BYSETPOS.
pure month_selection(rule: Rule, year: Int, month: Int, start_day: Int) -> List[Int] {
  let first = timezone.day_number(year, month, 1)
  let length = timezone.month_length(year, month)
  if ! rule.weekdays.is_empty() {
    let offsets = weekday_offsets(rule, first, length)
    return [first + offset for offset in offsets] when rule.month_days.is_empty()
    return [first + offset for offset in offsets if in_month_days(rule, offset + 1, length)]
  }

  if ! rule.month_days.is_empty() {
    return [first + day - 1 for day in range(1, length + 1) if in_month_days(rule, day, length)]
  }

  if start_day <= length { [first + start_day - 1] } else { [] }
}

# The days of one year, before BYSETPOS.
pure year_selection(rule: Rule, year: Int, start: timezone.DateTime) -> List[Int] {
  if rule.months.is_empty() and ! rule.weekdays.is_empty() {
    # Without BYMONTH a yearly rule counts its weekdays within the year.
    let first = timezone.day_number(year, 1, 1)
    let length = timezone.day_number(year + 1, 1, 1) - first
    return [first + offset for offset in weekday_offsets(rule, first, length)]
  }

  let months = if rule.months.is_empty() { [start.month] } else { rule.months }
  collect {
    for month in months {
      for day in month_selection(rule, year, month, start.day) { yield day }
    }
  }
}

pure positioned(rule: Rule, days: List[Int]) -> List[Int] {
  return days when rule.positions.is_empty()
  let size = days.len()
  [days[index] for index in range(size) if index + 1 in rule.positions or index - size in rule.positions]
}

## The period of a rule that holds a day: its number, counted in days, weeks from
## the week start, months or years.
export pure period_of(rule: Rule, day: Int) -> Int {
  match rule.frequency {
    Daily => day
    Weekly => (day - (weekday_of(day) - rule.week_start + 7) % 7 - rule.week_start + 3) / 7
    Monthly => {
      let civil = timezone.civil_day(day)
      civil.year * 12 + civil.month - 1
    }
    Yearly => timezone.civil_day(day).year
  }
}

## The days that `count` periods of a rule select, `first` and every INTERVAL after
## it, ascending, after BYSETPOS. `start` is DTSTART's date, which supplies what the rule
## leaves out. One call for many periods costs much less than one for each.
export pure selected_days(rule: Rule, first: Int, count: Int, start: timezone.DateTime) -> List[Int] {
  let {interval, months, week_offsets: offsets, week_start, ..} = rule
  match rule.frequency {
    Daily => collect {
      # A day is a set of one.
      return [] unless rule.positions.is_empty() or 1 in rule.positions or -1 in rule.positions
      let dated = ! months.is_empty() or ! rule.month_days.is_empty()
      for step in range(count) {
        let day = first + step * interval
        continue unless offsets.is_empty() or (weekday_of(day) - week_start + 7) % 7 in offsets
        if dated {
          let civil = timezone.civil_day(day)
          continue unless months.is_empty() or civil.month in months
          let length = timezone.month_length(civil.year, civil.month)
          continue unless rule.month_days.is_empty() or in_month_days(rule, civil.day, length)
        }

        yield day
      }
    }
    Weekly => collect {
      let weekday = weekday_of(timezone.day_number(start.year, start.month, start.day))
      let chosen = if offsets.is_empty() { [(weekday - week_start + 7) % 7] } else { offsets }
      let plain = months.is_empty() and rule.positions.is_empty()
      for step in range(count) {
        let week = first + step * interval
        let opening = week * 7 - 3 + week_start
        if plain {
          for offset in chosen { yield opening + offset }
          continue
        }

        let days = [opening + offset for offset in chosen]
        let limited = if months.is_empty() {
          days
        } else {
          [day for day in days if timezone.civil_day(day).month in months]
        }
        for day in positioned(rule, limited) { yield day }
      }
    }
    Monthly => collect {
      for step in range(count) {
        let period = first + step * interval
        let month = period % 12 + 1
        continue unless months.is_empty() or month in months
        for day in positioned(rule, ordered(month_selection(rule, period / 12, month, start.day))) { yield day }
      }
    }
    Yearly => collect {
      for step in range(count) {
        let year = first + step * interval
        for day in positioned(rule, ordered(year_selection(rule, year, start))) { yield day }
      }
    }
  }
}

## Name a rule error with its rule part, for diagnostics.
export pure describe(error: RuleError) -> Str {
  match error {
    InvalidRule(part) => "invalid-rule:" + part
    UnsupportedRule(part) => "unsupported-rule:" + part
    RuleLimit(part) => "rule-limit:" + part
  }
}
