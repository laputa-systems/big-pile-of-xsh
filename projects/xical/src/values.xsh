##! Typed RFC 5545 DATE, DATE-TIME, DURATION and UTC-OFFSET values.

use content
use lines
use timezone

## A property value was malformed or used an unsupported form.
export enum ValueError {
    InvalidTime,
    InvalidDuration,
    InvalidOffset,
    UnsupportedValueType,
    UnsupportedLeapSecond,
    InvalidZoneReference,
    InvalidParameter,
    InvalidText,
}

## How a time value relates to the time line.
## `Floating` has no zone, and `Zoned` names a TZID that is not resolved here.
export enum Form { DateOnly, Floating, Utc, Zoned(Str) }

## A DATE or DATE-TIME value; a `DateOnly` value has a zero time of day.
export type Time = {form: Form, civil: timezone.DateTime}

## An RFC 5545 duration with its fields as written.
## `timed` says whether it has a time part, which `PT0S` has and `P0D` has not.
export type Span = {
  negative: Bool,
  weeks: Int,
  days: Int,
  timed: Bool,
  hours: Int,
  minutes: Int,
  seconds: Int,
}

## Largest number accepted in one duration field.
export const MAX_DURATION_FIELD = 2147483647

# Read exactly `width` ASCII digits.
pure digits(text: Str, offset: Int, width: Int) -> Int? {
  return null when offset + width > text.byte_len()
  var value = 0
  for index in range(offset, offset + width) {
    let b = text.byte_at(index) ?? 0
    return null when b < 48 or b > 57
    value = value * 10 + b - 48
  }

  value
}

pure parse_civil(text: Str, dated: Bool) -> Result[timezone.DateTime, ValueError] {
  return Err(InvalidTime) when dated and text.byte_len() != 8
  return Err(InvalidTime) when ! dated and (text.byte_len() != 15 or text.byte_at(8) != 84)
  let clock = if dated { "000000" } else { text.byte_slice(9) }
  let civil = timezone.DateTime(
    year: digits(text, 0, 4) ?? -1,
    month: digits(text, 4, 2) ?? -1,
    day: digits(text, 6, 2) ?? -1,
    hour: digits(clock, 0, 2) ?? -1,
    minute: digits(clock, 2, 2) ?? -1,
    second: digits(clock, 4, 2) ?? -1,
  )
  return Err(UnsupportedLeapSecond) when civil.second == 60
  return Err(InvalidTime) unless timezone.valid_date_time(civil)
  Ok(civil)
}

pure lone_parameter(line: content.ParameterizedLine, name: Str) -> Result[Str?, ValueError] {
  if let Ok(value) = content.single_parameter(line, name) {
    Ok(value)
  } else {
    Err(InvalidParameter)
  }
}

## Parse one DATE or DATE-TIME property such as DTSTART.
## The VALUE parameter alone selects DATE, so a bare date without it is invalid.
export pure parse_time(line: content.ParameterizedLine) -> Result[Time, ValueError] {
  let kind = (lone_parameter(line, "VALUE")? ?? "DATE-TIME").upper()
  let zone = lone_parameter(line, "TZID")?
  if kind == "DATE" {
    return Err(InvalidZoneReference) when zone != null
    return Ok({form: DateOnly, civil: parse_civil(line.value, true)?})
  }

  return Err(UnsupportedValueType) when kind != "DATE-TIME"
  if line.value.ends_with("Z") {
    return Err(InvalidZoneReference) when zone != null
    let civil = parse_civil(line.value.byte_slice(0, line.value.byte_len() - 1), false)?
    return Ok({form: Utc, civil})
  }

  let civil = parse_civil(line.value, false)?
  if let tzid = zone {
    return Err(InvalidZoneReference) when tzid.is_empty()
    return Ok({form: Zoned(tzid), civil})
  }

  Ok({form: Floating, civil})
}

pure date_text(civil: timezone.DateTime) -> Str {
  f"{civil.year:04}{civil.month:02}{civil.day:02}"
}

## Build the property that writes one DATE or DATE-TIME value.
export pure time_line(name: Str, value: Time) -> Result[content.ParameterizedLine, ValueError] {
  let civil = value.civil
  return Err(InvalidTime) unless timezone.valid_date_time(civil)
  let date = date_text(civil)
  let clock = f"{civil.hour:02}{civil.minute:02}{civil.second:02}"
  match value.form {
    DateOnly => {
      return Err(InvalidTime) when clock != "000000"
      Ok({name: name, parameters: [{name: "VALUE", values: ["DATE"]}], value: date})
    }
    Floating => Ok({name: name, parameters: [], value: date + "T" + clock})
    Utc => Ok({name: name, parameters: [], value: date + "T" + clock + "Z"})
    Zoned(tzid) => {
      return Err(InvalidZoneReference) when tzid.is_empty()
      Ok({name: name, parameters: [{name: "TZID", values: [tzid]}], value: date + "T" + clock})
    }
  }
}

## Check that a DURATION property names no other value type.
export pure check_duration_type(line: content.ParameterizedLine) -> Result[Unit, ValueError] {
  let kind = (lone_parameter(line, "VALUE")? ?? "DURATION").upper()
  return Err(UnsupportedValueType) when kind != "DURATION"
  Ok()
}

## Parse a DURATION value under the RFC 5545 section 3.3.6 grammar.
## Weeks stand alone, and a time part may not skip minutes between H and S.
export pure parse_duration(text: Str) -> Result[Span, ValueError] {
  let length = text.byte_len()
  let first = text.byte_at(0) ?? 0
  var index = if first in [43, 45] { 1 } else { 0 }
  return Err(InvalidDuration) when text.byte_at(index) != 80
  index += 1
  # Field slots follow the order W, D, H, M, S; `next` is the lowest slot still allowed.
  var fields = [0, 0, 0, 0, 0]
  var next = 0
  var timed = false
  var pending = false
  while index < length {
    if (text.byte_at(index) ?? 0) == 84 {
      return Err(InvalidDuration) when timed or next == 5
      timed = true
      pending = true
      next = 2
      index += 1
      continue
    }

    var value = 0
    let start = index
    while index < length {
      let b = text.byte_at(index) ?? 0
      break when b < 48 or b > 57
      value = value * 10 + b - 48
      return Err(InvalidDuration) when value > MAX_DURATION_FIELD
      index += 1
    }

    return Err(InvalidDuration) when index == start or index >= length
    let unit = text.byte_at(index) ?? 0
    let slot = match unit {
      87 => 0,
      68 => 1,
      72 => 2,
      77 => 3,
      83 => 4,
      else => -1,
    }
    return Err(InvalidDuration) when slot < next or timed != (slot >= 2)
    return Err(InvalidDuration) when slot > next and next > 2
    fields[slot] = value
    # Nothing may follow weeks.
    next = if slot == 0 { 5 } else { slot + 1 }
    pending = false
    index += 1
  }

  return Err(InvalidDuration) when next == 0 or pending
  Ok({
    negative: first == 45,
    weeks: fields[0],
    days: fields[1],
    timed,
    hours: fields[2],
    minutes: fields[3],
    seconds: fields[4],
  })
}

## Write a duration within the RFC 5545 grammar, omitting zero fields it allows.
export pure duration_text(value: Span) -> Result[Str, ValueError] {
  let fields = [value.weeks, value.days, value.hours, value.minutes, value.seconds]
  for field in fields {
    return Err(InvalidDuration) when field < 0 or field > MAX_DURATION_FIELD
  }

  let sign = if value.negative { "-" } else { "" }
  let timed = value.hours != 0 or value.minutes != 0 or value.seconds != 0
  return Err(InvalidDuration) when timed and ! value.timed
  if value.weeks != 0 {
    return Err(InvalidDuration) when value.days != 0 or timed
    return Ok(f"{sign}P{value.weeks}W")
  }

  return Ok(sign + (if value.timed { "PT0S" } else { "P0D" })) when value.days == 0 and ! timed
  let days = if value.days != 0 { f"{value.days}D" } else { "" }
  return Ok(sign + "P" + days) unless timed
  let hours = if value.hours != 0 { f"{value.hours}H" } else { "" }
  # The grammar has no form that goes from hours straight to seconds.
  let bridged = value.minutes != 0 or (value.hours != 0 and value.seconds != 0)
  let minutes = if bridged { f"{value.minutes}M" } else { "" }
  let seconds = if value.seconds != 0 { f"{value.seconds}S" } else { "" }
  Ok(sign + "P" + days + "T" + hours + minutes + seconds)
}

## Whether one civil time precedes another on the same clock.
export pure is_before(first: timezone.DateTime, second: timezone.DateTime) -> Bool {
  let left = [first.year, first.month, first.day, first.hour, first.minute, first.second]
  let right = [second.year, second.month, second.day, second.hour, second.minute, second.second]
  for index in range(6) {
    return left[index] < right[index] when left[index] != right[index]
  }

  false
}

## Name a value error for diagnostics.
export pure describe(error: ValueError) -> Str {
  match error {
    InvalidTime => "invalid-time"
    InvalidDuration => "invalid-duration"
    InvalidOffset => "invalid-offset"
    UnsupportedValueType => "unsupported-value-type"
    UnsupportedLeapSecond => "unsupported-leap-second"
    InvalidZoneReference => "invalid-zone-reference"
    InvalidParameter => "invalid-parameter"
    InvalidText => "invalid-text"
  }
}

## Parse a UTC-OFFSET value such as `-0500` into seconds east of UTC.
export pure parse_offset(text: Str) -> Result[Int, ValueError] {
  let sign = text.byte_at(0) ?? 0
  return Err(InvalidOffset) when sign not in [43, 45] or text.byte_len() not in [5, 7]
  let hours = digits(text, 1, 2) ?? 24
  let minutes = digits(text, 3, 2) ?? 60
  let seconds = if text.byte_len() == 7 { digits(text, 5, 2) ?? 60 } else { 0 }
  return Err(InvalidOffset) when hours > 23 or minutes > 59 or seconds > 59
  let offset = hours * 3600 + minutes * 60 + seconds
  # RFC 5545 section 3.3.14 forbids a negative zero.
  return Err(InvalidOffset) when sign == 45 and offset == 0
  Ok(if sign == 45 { -offset } else { offset })
}
