##! Named zones from the compiled files of a tzdata release (TZif, RFC 9636).
##!
##! A zone becomes a VTIMEZONE of the calendar, so `zones` and `occurrences` need nothing
##! else and the calendar can be written out with it. The caller names the directory of the
##! files. The host's own is never looked up.

use calendar
use content
use timezone
use zones

## Why a zone has no definition.
export error TzifError = Damaged(message: Str) | Missing(tzid: Str) | Window | Calendar(error: zones.ZoneError)

## One local time of a zone.
export type LocalType = {offset: Int, dst: Bool, name: Str}

## A zone file: the changes it lists, the type after each of them, and the rule for later
## years in the form of the variable TZ.
export type ZoneFile = {at: List[Int], after: List[Int], types: List[LocalType], rule: Str}

## A change of local time at a UTC instant.
export type Change = {at: Int, from: LocalType, to: LocalType}

# A yearly date of a rule and its seconds after local midnight.
type RuleDate = {form: Str, month: Int, week: Int, day: Int, seconds: Int}

type Rule = {standard: LocalType, daylight: LocalType?, start: RuleDate, end: RuleDate}

const MAX_FILE = 262144

# The widest window, the one that `occurrences` can ask for.
const MAX_YEARS = 248

const HEADER = 44

const NO_DATE = RuleDate(form: "", month: 0, week: 0, day: 0, seconds: 0)

pure number(data: Bytes, at: Int, width: Int) -> Result[Int, TzifError] {
  if let Ok(value) = bytes.unpack_signed(data, at, width, "big") { return Ok(value) }
  Err(.Damaged("the file ends early"))
}

# Header counts: UTC flags, standard flags, leap seconds, changes, types, characters.
pure counts(data: Bytes, at: Int) -> Result[List[Int], TzifError] {
  fail .Damaged("no TZif header") unless at + HEADER <= data.len() and data.slice(at, 4) == b"TZif"

  let found = [number(data, at + 20 + 4 * i, 4)? for i in range(6)]
  fail .Damaged("a count is negative") when found |> any { . < 0 }
  Ok(found)
}

pure name_at(names: Bytes, at: Int) -> Result[Str, TzifError] {
  var end = at
  while (names.byte_at(end) ?? 0) != 0 { end += 1 }

  if let Ok(text) = names[at..end].utf8() { return Ok(text) }
  Err(.Damaged("a name is no text"))
}

## Reads a zone file of version 2 or later. Its first half, with 32-bit times, is passed over.
export pure parse(data: Bytes) -> Result[ZoneFile, TzifError] {
  fail .Damaged("the file is too large") when data.len() > MAX_FILE

  let old = counts(data, 0)?
  fail .Damaged("version 1 has no rule for later years") when data.byte_at(4) == 0

  let second = HEADER + old[3] * 5 + old[4] * 6 + old[5] + old[2] * 8 + old[1] + old[0]
  let sizes = counts(data, second)?
  let flags = sizes[0] + sizes[1]
  let count = sizes[3]
  let kinds = sizes[4]
  let letters = sizes[5]
  fail .Damaged("leap seconds are not supported") when sizes[2] != 0
  fail .Damaged("no local time type") when kinds == 0

  let times = second + HEADER
  let types = times + count * 9
  let names = types + kinds * 6
  let footer = names + letters + flags
  fail .Damaged("the file ends early") when footer + 2 > data.len()
  let texts = data.slice(names, letters)
  let after = [data.byte_at(times + count * 8 + i) ?? 0 for i in range(count)]
  fail .Damaged("a change to an unknown type") when after |> any { . >= kinds }
  let at = [number(data, times + 8 * i, 8)? for i in range(count)]
  for i in range(count) { fail .Damaged("changes out of order") when i > 0 and at[i] <= at[i - 1] }

  let locals: List[LocalType] = collect {
    for i in range(kinds) {
      let place = types + 6 * i
      yield LocalType(
        number(data, place, 4)?,
        data.byte_at(place + 4) == 1,
        name_at(texts, data.byte_at(place + 5) ?? 0)?,
      )
    }
  }
  fail .Damaged("an offset of a day or more") when locals |> any { .offset <= -86400 or .offset >= 86400 }
  let rule = data[footer..].utf8() ?? ""
  fail .Damaged("no rule for later years") unless rule.starts_with("\n") and rule.ends_with("\n")
  Ok(ZoneFile(at:, after:, types: locals, rule: rule.trim()))
}

type Scanned = {text: Str, rest: Str}

pure span(text: Str, allowed: Str) -> Scanned {
  var end = 0
  while end < text.byte_len() and text.byte_slice(end, 1) in allowed { end += 1 }

  Scanned(text: text.byte_slice(0, end), rest: text.byte_slice(end))
}

# A zone name, plain or in angle brackets.
pure zone_name(text: Str) -> Result[Scanned, TzifError] {
  if text.starts_with("<") {
    let end = text.find(">") ?? 0
    fail .Damaged("a name in the rule has no end") when end == 0
    return Ok(Scanned(text: text.byte_slice(1, end - 1), rest: text.byte_slice(end + 1)))
  }

  let found = span(text, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
  fail .Damaged("the rule has no name") when found.text.is_empty()
  Ok(found)
}

# [+-]h[:mm[:ss]] in seconds.
pure clock(text: Str) -> Result[Int, TzifError] {
  let negative = text.starts_with("-")
  let digits = if negative or text.starts_with("+") { text.byte_slice(1) } else { text }
  let parts = digits.split(":")
  fail .Damaged("a time in the rule has too many parts") when parts.len() > 3
  var seconds = 0
  var unit = 3600
  for part in parts {
    let value = part.parse_int_decimal() ?? -1
    fail .Damaged("a time in the rule is no number") when value < 0 or value > 167
    seconds += value * unit
    unit /= 60
  }

  Ok(if negative { -seconds } else { seconds })
}

pure rule_date(text: Str) -> Result[RuleDate, TzifError] {
  let parts = text.split("/")
  let seconds = if parts.len() == 2 { clock(parts[1])? } else { 7200 }
  let date = parts[0]
  if date.starts_with("M") {
    let fields = [field.parse_int_decimal() ?? -1 for field in date.byte_slice(1).split(".")]
    fail .Damaged("a date in the rule needs three numbers") when fields.len() != 3
    let month = fields[0]
    let week = fields[1]
    let day = fields[2]
    fail .Damaged("a date in the rule is out of range") when month < 1 or month > 12 or week < 1 or week > 5 or day < 0 or day > 6
    return Ok(RuleDate(form: "M", month:, week:, day:, seconds:))
  }

  let form = if date.starts_with("J") { "J" } else { "N" }
  let day = date.replace("J", with: "").parse_int_decimal() ?? -1
  fail .Damaged("a day in the rule is out of range") when day < 0 or day > 365
  Ok(RuleDate(form:, month: 0, week: 0, day:, seconds:))
}

pure parse_rule(text: Str) -> Result[Rule, TzifError] {
  let first = zone_name(text)?
  let west = span(first.rest, "+-0123456789:")
  # The sign in TZ counts west of Greenwich.
  let standard = LocalType(-clock(west.text)?, false, first.text)
  return Ok(Rule(standard:, daylight: null, start: NO_DATE, end: NO_DATE)) when west.rest.is_empty()

  let second = zone_name(west.rest)?
  let own = span(second.rest, "+-0123456789:")
  let offset = if own.text.is_empty() { standard.offset + 3600 } else { -clock(own.text)? }
  let dates = own.rest.split(",")
  fail .Damaged("the rule has no dates") when dates.len() != 3 or ! dates[0].is_empty()
  let daylight = LocalType(offset:, dst: true, name: second.text)
  Ok(Rule(standard:, daylight:, start: rule_date(dates[1])?, end: rule_date(dates[2])?))
}

# The local seconds of a rule date in one year.
pure rule_seconds(date: RuleDate, year: Int) -> Int {
  let first = timezone.day_number(year, 1, 1)
  if date.form == "J" {
    # Day 60 is March 1 in every year.
    let leap = timezone.day_number(year, 3, 1) - first == 60
    let extra = if leap and date.day >= 60 { 1 } else { 0 }
    return (first + date.day - 1 + extra) * 86400 + date.seconds
  }

  return (first + date.day) * 86400 + date.seconds when date.form == "N"

  let month = timezone.day_number(year, date.month, 1)
  let next = if date.month == 12 { timezone.day_number(year + 1, 1, 1) } else { timezone.day_number(year, date.month + 1, 1) }
  # 1970-01-01 was a Thursday, and Sunday is 0 here.
  let weekday = ((month + 4) % 7 + 7) % 7
  var day = month + (date.day - weekday + 7) % 7 + 7 * (date.week - 1)
  day -= 7 when day >= next
  day * 86400 + date.seconds
}

## The changes of a zone from the first one of the file through the end of `last_year`.
export pure changes(file: ZoneFile, last_year: Int) -> Result[List[Change], TzifError] {
  var current = file.types[0]
  var found: List[Change] = []
  for i in range(file.at.len()) {
    let next = file.types[file.after[i]]
    found += [Change(at: file.at[i], from: current, to: next)]
    current = next
  }

  return Ok(found) when file.rule.is_empty()

  let rule = parse_rule(file.rule)?
  guard let daylight = rule.daylight else { return Ok(found) }
  let last = if file.at.is_empty() { -4611686018427387904 } else { file.at[-1] }
  let from = if file.at.is_empty() { 1900 } else { timezone.civil_day(last / 86400).year }
  let later: List[Change] = collect {
    for year in range(from, last_year + 2) {
      yield Change(at: rule_seconds(rule.start, year) - rule.standard.offset, from: rule.standard, to: daylight)
      yield Change(at: rule_seconds(rule.end, year) - daylight.offset, from: daylight, to: rule.standard)
    }
  }
  for change in later |> where .at > last |> sort-by .at {
    # The year of the last listed change may begin inside a period of the rule.
    continue when change.to == current

    found += [{...change, from: current}]
    current = change.to
  }

  Ok(found)
}

pure two(value: Int) -> Str { f"{value:02}" }

pure stamp(seconds: Int) -> Result[Str, TzifError] {
  guard let time = timezone.to_local(timezone.Timezone(0, []), seconds) else { fail .Window() }
  Ok(f"{time.year:04}{two(time.month)}{two(time.day)}T{two(time.hour)}{two(time.minute)}{two(time.second)}")
}

pure offset_text(offset: Int) -> Str {
  let size = if offset < 0 { -offset } else { offset }
  let sign = if offset < 0 { "-" } else { "+" }
  let seconds = if size % 60 == 0 { "" } else { two(size % 60) }
  f"{sign}{two(size / 3600)}{two(size % 3600 / 60)}{seconds}"
}

pure property(name: Str, value: Str) -> content.ParameterizedLine {
  content.ParameterizedLine(name:, parameters: [], value:)
}

pure observance(from: LocalType, to: LocalType, starts: List[Int]) -> Result[calendar.Component, TzifError] {
  let times = [stamp(at + from.offset)? for at in starts]
  let head = [
    property("DTSTART", times[0]),
    property("TZOFFSETFROM", offset_text(from.offset)),
    property("TZOFFSETTO", offset_text(to.offset)),
    property("TZNAME", content.encode_text(to.name) ?? ""),
  ]
  let more = if times.len() > 1 { [property("RDATE", times[1..].join(","))] } else { [] }
  Ok(calendar.Component(name: if to.dst { "DAYLIGHT" } else { "STANDARD" }, depth: 2, properties: head + more))
}

## The VTIMEZONE of a zone. It is exact for the UTC years from `first_year` through
## `last_year` and says nothing of others. Every change is listed, because rules such as
## "the Saturday after the fourth Thursday" have no short form in RFC 5545.
export pure definition(
  tzid: Str,
  file: ZoneFile,
  first_year: Int,
  last_year: Int,
) -> Result[List[calendar.Component], TzifError] {
  fail .Window() when first_year < 3 or last_year > 9996 or last_year < first_year or last_year - first_year >= MAX_YEARS

  let from = timezone.day_number(first_year - 1, 1, 1) * 86400
  let to = timezone.day_number(last_year + 2, 1, 1) * 86400
  var opening = file.types[0]
  let kept: List[Change] = collect {
    for change in changes(file, last_year)? {
      if change.at <= from { opening = change.to } else if change.at < to { yield change }
    }
  }

  var groups: Map[List[Int]] = {}
  var kinds: Map[Change] = {}
  for change in kept {
    let key = f"{change.from.offset} {change.to.offset} {change.to.dst} {change.to.name}"
    groups[key] = [@groups.get(key) ?? [], change.at]
    kinds[key] = change
  }

  let name = content.encode_text(tzid) ?? { |_| fail .Damaged("the name of the zone is no text") }
  let parts = [observance(kinds[key].from, kinds[key].to, groups[key])? for key in groups.keys()]
  Ok(
    [
      calendar.Component(name: "VTIMEZONE", depth: 1, properties: [property("TZID", name)]),
      observance(opening, opening, [from])?,
      @parts,
    ],
  )
}

# The zones that a calendar names and does not define, with the first and last year of the
# times it gives in them.
pure undefined(source: calendar.Calendar) -> Result[Map[List[Int]], TzifError] {
  let defined = zones.definitions(source) ?? { |error| fail .Calendar(error) }
  var spans: Map[List[Int]] = {}
  for component in source.components {
    for line in component.properties {
      for parameter in line.parameters {
        continue when parameter.name.upper() != "TZID" or parameter.values.len() != 1

        let tzid = parameter.values[0]
        continue when tzid in defined

        let years = [value.byte_slice(0, 4).parse_int_decimal() ?? 0 for value in line.value.split(",")] |> sort
        let known = spans.get(tzid) ?? years
        spans[tzid] = [known[0], known[-1], years[0], years[-1]] |> sort
      }
    }
  }

  Ok(spans)
}

## The calendar with a definition of each zone that it names and lacks, from the zone files in
## `directory`. They hold for every time the calendar gives in the zone and for its recurring
## events through `last_year`. A name cannot lead out of the directory.
export proc complete(
  source: calendar.Calendar,
  directory: Path,
  last_year: Int,
) -> Result[calendar.Calendar, TzifError] {
  let wanted = undefined(source)?
  return Ok(source) when wanted.is_empty()

  var components = source.components
  let root = fs.open_root(directory) ?? { |error| fail .Damaged(f"no zone files: {error.message}") }
  for {key: tzid, value: years} in wanted {
    guard let inside = fp"{tzid}".require(RelPath) else { fail .Missing(tzid) }
    let data = root.read_bytes(inside) ?? { |_| fail .Missing(tzid) }
    let last = if years[-1] > last_year { years[-1] } else { last_year }
    components += definition(tzid, parse(data)?, years[0], last)?
  }

  Ok(calendar.Calendar(components:))
}

## One line for a person.
export pure describe(error: TzifError) -> Str {
  match error {
    TzifError.Damaged {message} => f"damaged-zone-file:{message}"
    TzifError.Missing {tzid} => f"unknown-zone:{tzid}"
    TzifError.Window => "zone-span"
    TzifError.Calendar {error: inner} => zones.describe(inner)
  }
}
