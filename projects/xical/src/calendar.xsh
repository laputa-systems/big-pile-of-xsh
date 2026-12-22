##! Bounded VCALENDAR parsing, validation and emission with typed VEVENT times.

use content
use lines
use values

## A calendar was malformed, unsupported or outside the supported bounds.
export enum CalendarError {
    InvalidStructure,
    TooDeep,
    TooManyComponents,
    TooManyLines,
    MissingProperty(Str),
    RepeatedProperty(Str),
    UnsupportedVersion,
    UnsupportedScale,
    ConflictingEnd,
    InvalidEnd,
    Line(lines.LineError),
    Value(Str, values.ValueError),
}

## One component with its properties in wire order.
## `depth` is 0 for VCALENDAR and one more than the parent's elsewhere.
export type Component = {name: Str, depth: Int, properties: List[content.ParameterizedLine]}

## A calendar as its components in wire order, parents before children.
## The first component is the VCALENDAR.
export type Calendar = {components: List[Component]}

## How an event states its end.
export enum End { Implicit, At(values.Time), Lasting(values.Span) }

## The typed view of a VEVENT.
## `others` holds every property other than UID, DTSTAMP, DTSTART, DTEND and DURATION.
## `extensions` maps those names to their parameters other than VALUE and TZID.
export type Event = {
  uid: Str,
  stamp: values.Time,
  start: values.Time?,
  end: End,
  others: List[content.ParameterizedLine],
  extensions: Map[List[content.Parameter]],
}

## Maximum component nesting, counting the VCALENDAR.
export const MAX_DEPTH = 8

## Maximum components in one calendar.
export const MAX_COMPONENTS = 4096

## Maximum unfolded content lines in one calendar.
export const MAX_LINES = 65536

const EVENT_PROPERTIES = ["UID", "DTSTAMP", "DTSTART", "DTEND", "DURATION"]

pure parse_line(text: Str) -> Result[content.ParameterizedLine, CalendarError] {
  match content.parse_parameterized(text) {
    Ok(line) => {
      return Err(Line(lines.InvalidLine)) unless content.valid_value(line.value)
      Ok(line)
    }
    Err(error) => Err(Line(error))
  }
}

pure parse_components(input: Bytes) -> Result[List[Component], CalendarError] {
  guard let logical = lines.logical_lines(input) else { |error|
    return Err(Line(error))
  }
  return Err(TooManyLines) when logical.len() > MAX_LINES
  var components: List[Component] = []
  # Names of the open components, and the properties of the innermost one while it
  # still accepts them. RFC 5545 puts properties before nested components.
  var open = []
  var properties: List[content.ParameterizedLine] = []
  var accepting = false
  for text in logical {
    let line = parse_line(text)?
    let name = line.name.upper()
    if name == "BEGIN" {
      return Err(InvalidStructure) unless line.parameters.is_empty() and content.valid_name(line.value)
      # One VCALENDAR per input: nothing may follow the first one.
      return Err(InvalidStructure) when open.is_empty() and ! components.is_empty()
      return Err(TooDeep) when open.len() >= MAX_DEPTH
      return Err(TooManyComponents) when components.len() >= MAX_COMPONENTS
      if accepting {
        components[components.len() - 1].properties = properties
      }

      components += [{name: line.value, depth: open.len(), properties: []}]
      open += [line.value.upper()]
      properties = []
      accepting = true
    } else if name == "END" {
      return Err(InvalidStructure) when open.is_empty() or ! line.parameters.is_empty()
      return Err(InvalidStructure) when line.value.upper() != open[-1]
      if accepting {
        components[components.len() - 1].properties = properties
      }

      open = open[0..open.len() - 1]
      accepting = false
    } else {
      return Err(InvalidStructure) unless accepting
      properties += [line]
    }
  }

  return Err(InvalidStructure) unless open.is_empty()
  Ok(components)
}

pure named(component: Component, name: Str) -> List[content.ParameterizedLine] {
  [line for line in component.properties if line.name.upper() == name]
}

## Return the property with an uppercase name, or null when it is absent.
## A repeated property is rejected.
export pure property(component: Component, name: Str) -> Result[content.ParameterizedLine?, CalendarError] {
  let found = named(component, name)
  return Ok(null) when found.is_empty()
  return Err(RepeatedProperty(name)) when found.len() > 1
  Ok(found[0])
}

pure required(component: Component, name: Str) -> Result[content.ParameterizedLine, CalendarError] {
  if let line = property(component, name)? {
    return Ok(line)
  }

  Err(MissingProperty(name))
}

pure time_of(name: Str, line: content.ParameterizedLine) -> Result[values.Time, CalendarError] {
  match values.parse_time(line) {
    Ok(value) => Ok(value)
    Err(error) => Err(Value(name, error))
  }
}

pure check_end(start: values.Time, end: End) -> Result[Unit, CalendarError] {
  match end {
    Implicit => ()
    At(finish) => {
      # DTEND shares DTSTART's value type, and is floating exactly when DTSTART is.
      let dated = start.form is .DateOnly
      let floating = start.form is .Floating
      return Err(InvalidEnd) when dated != (finish.form is .DateOnly)
      return Err(InvalidEnd) when floating != (finish.form is .Floating)
      # Times in different zones are ordered only once both zones are resolved.
      if start.form == finish.form {
        return Err(InvalidEnd) unless values.is_before(start.civil, finish.civil)
      }
    }
    Lasting(span) => {
      return Err(InvalidEnd) when span.negative
      return Err(InvalidEnd) when start.form is .DateOnly and span.timed
    }
  }

  Ok()
}

## Read a VEVENT into typed times and validate its required properties.
## DTSTART may be absent only when the calendar has a METHOD.
export pure event(component: Component, method = false) -> Result[Event, CalendarError] {
  return Err(InvalidStructure) when component.name.upper() != "VEVENT"
  guard let uid = content.decode_text(required(component, "UID")?.value) else {
    return Err(Value("UID", .InvalidText))
  }
  let stamp = time_of("DTSTAMP", required(component, "DTSTAMP")?)?
  return Err(Value("DTSTAMP", .InvalidTime)) unless stamp.form is .Utc
  var start: values.Time? = null
  if let line = property(component, "DTSTART")? {
    start = time_of("DTSTART", line)?
  }

  return Err(MissingProperty("DTSTART")) when start == null and ! method
  let finish = property(component, "DTEND")?
  let lasting = property(component, "DURATION")?
  return Err(ConflictingEnd) when finish != null and lasting != null
  var end: End = Implicit
  if let line = finish {
    end = At(time_of("DTEND", line)?)
  } else if let line = lasting {
    match values.check_duration_type(line) {
      Ok(_) => ()
      Err(error) => return Err(Value("DURATION", error))
    }

    match values.parse_duration(line.value) {
      Ok(value) => end = Lasting(value)
      Err(error) => return Err(Value("DURATION", error))
    }
  }

  if let begun = start {
    check_end(begun, end)
  }

  var extensions: Map[List[content.Parameter]] = {}
  for line in component.properties {
    let extra = [parameter for parameter in line.parameters if parameter.name.upper() not in ["VALUE", "TZID"]]
    if line.name.upper() in EVENT_PROPERTIES and ! extra.is_empty() {
      extensions[line.name.upper()] = extra
    }
  }

  Ok(
    {
      uid,
      stamp,
      start,
      end,
      others: [line for line in component.properties if line.name.upper() not in EVENT_PROPERTIES],
      extensions,
    },
  )
}

## Validate structure and required properties and return the calendar unchanged.
## Components other than VCALENDAR and VEVENT are checked for placement only.
export pure validate(calendar: Calendar) -> Result[Calendar, CalendarError] {
  let components = calendar.components
  return Err(InvalidStructure) when components.len() < 2
  return Err(TooManyComponents) when components.len() > MAX_COMPONENTS
  let root = components[0]
  return Err(InvalidStructure) when root.name.upper() != "VCALENDAR" or root.depth != 0
  let _ = required(root, "PRODID")?
  return Err(UnsupportedVersion) when required(root, "VERSION")?.value != "2.0"
  if let scale = property(root, "CALSCALE")? {
    return Err(UnsupportedScale) when scale.value.upper() != "GREGORIAN"
  }

  let method = property(root, "METHOD")? != null
  var depth = 0
  for component in components[1..] {
    return Err(InvalidStructure) when component.depth < 1 or component.depth > depth + 1
    return Err(TooDeep) when component.depth >= MAX_DEPTH
    depth = component.depth
    let name = component.name.upper()
    return Err(InvalidStructure) when name == "VCALENDAR"
    if name == "VEVENT" {
      return Err(InvalidStructure) when depth != 1
      let _ = event(component, method:)?
    }
  }

  Ok(calendar)
}

## Parse and validate one CRLF-terminated VCALENDAR.
## Unknown components, properties and parameters keep their spelling and order.
export pure parse(input: Bytes) -> Result[Calendar, CalendarError] {
  validate(Calendar(parse_components(input)?))
}

## Validate a calendar and write it with RFC 5545 folding.
## A result that `parse` would refuse for its size or line count is an error.
export pure emit(calendar: Calendar) -> Result[Str, CalendarError] {
  let components = validate(calendar)?.components
  var count = 0
  for component in components {
    count += component.properties.len() + 2
  }

  return Err(TooManyLines) when count > MAX_LINES
  var open = []
  let output: List[Str] = collect {
    for component in components {
      while open.len() > component.depth {
        yield "END:" + open[-1] + "\r\n"
        open = open[0..open.len() - 1]
      }

      return Err(InvalidStructure) unless content.valid_name(component.name)
      yield "BEGIN:" + component.name + "\r\n"
      open += [component.name]
      for line in component.properties {
        return Err(InvalidStructure) when line.name.upper() in ["BEGIN", "END"]
        match content.serialize_parameterized(line) {
          Ok(text) => yield text
          Err(error) => return Err(Line(error))
        }
      }
    }

    while ! open.is_empty() {
      yield "END:" + open[-1] + "\r\n"
      open = open[0..open.len() - 1]
    }
  }
  let text = output.join("")
  return Err(Line(.TooLarge)) when text.byte_len() > lines.MAX_OCTETS
  Ok(text)
}

pure written(name: Str, value: values.Time) -> Result[content.ParameterizedLine, CalendarError] {
  match values.time_line(name, value) {
    Ok(line) => Ok(line)
    Err(error) => Err(Value(name, error))
  }
}

## Build a VEVENT component directly below the VCALENDAR from typed values.
## The typed properties come first, then `others` in order.
export pure event_component(value: Event) -> Result[Component, CalendarError] {
  guard let uid = content.encode_text(value.uid) else {
    return Err(Value("UID", .InvalidText))
  }
  var properties = [
    content.ParameterizedLine(name: "UID", parameters: [], value: uid),
    written("DTSTAMP", value.stamp)?,
  ]
  if let start = value.start {
    properties += [written("DTSTART", start)?]
  }

  match value.end {
    Implicit => ()
    At(finish) => properties += [written("DTEND", finish)?]
    Lasting(span) => {
      match values.duration_text(span) {
        Ok(text) => properties += [content.ParameterizedLine(name: "DURATION", parameters: [], value: text)]
        Err(error) => return Err(Value("DURATION", error))
      }
    }
  }

  let extended = [
    content.ParameterizedLine(
      name: line.name,
      parameters: line.parameters + (value.extensions.get(line.name) ?? []),
      value: line.value,
    )
    for line in properties
  ]
  Ok({name: "VEVENT", depth: 1, properties: extended + value.others})
}

## Name a calendar error, with its property where it has one, for diagnostics.
export pure describe(error: CalendarError) -> Str {
  match error {
    InvalidStructure => "invalid-structure"
    TooDeep => "too-deep"
    TooManyComponents => "too-many-components"
    TooManyLines => "too-many-lines"
    MissingProperty(name) => "missing-property:" + name
    RepeatedProperty(name) => "repeated-property:" + name
    UnsupportedVersion => "unsupported-version"
    UnsupportedScale => "unsupported-scale"
    ConflictingEnd => "conflicting-end"
    InvalidEnd => "invalid-end"
    Line(.TooLarge) => "too-large"
    Line(_) => "invalid-line"
    Value(name, cause) => f"{values.describe(cause)}:{name}"
  }
}
