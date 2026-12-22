##! Print what the native calendar modules read from controlled .ics files and
##! write their emission, for comparison with libical by reference/calendar.c.

use calendar
use content
use values
use zones

# Compared as decoded text, since libical may write another escape for the same text.
const TEXT = ["SUMMARY", "DESCRIPTION", "LOCATION", "COMMENT", "UID"]

# What one input yields: the fields read, a copy that keeps every line, and a
# copy whose events were rebuilt from their typed values.
type Report = {fields: List[Str], copy: Str, rebuilt: Str}

pure civil(value: values.Time) -> Str {
  let c = value.civil
  f"{c.year:04}-{c.month:02}-{c.day:02} {c.hour:02}:{c.minute:02}:{c.second:02}"
}

pure shown(value: values.Time) -> Str {
  match value.form {
    values.DateOnly => "date " + civil(value)
    values.Floating => "floating " + civil(value)
    values.Utc => "utc " + civil(value)
    values.Zoned(tzid) => f"zoned[{tzid}] {civil(value)}"
  }
}

pure end_text(end: calendar.End) -> Str {
  match end {
    calendar.Implicit => "end none"
    calendar.At(finish) => f"end {shown(finish)}"
    calendar.Lasting(span) => f"duration {span.negative} {span.weeks} {span.days} {span.hours} {span.minutes} {span.seconds}"
  }
}

pure property_fields(line: content.ParameterizedLine) -> Result[List[Str], calendar.CalendarError] {
  let name = line.name.upper()
  Ok(
    collect {
      yield f"property {name}"
      for parameter in line.parameters {
        let key = parameter.name.upper()
        yield f"parameter {key}={parameter.values.join(",")}" when key != "VALUE"
      }
    
      if name in TEXT or name.starts_with("X-") {
        guard let text = content.decode_text(line.value) else { |error|
          fail .Line(error)
        }
        yield f"text {text.replace("\n", with: "<LF>")}"
      } else if name != "DURATION" {
        yield f"value {line.value}"
      }
    },
  )
}

# The end the event lasts until, and the UTC instants of both ends where they have one.
pure resolved_end(source: calendar.Calendar, event: calendar.Event) -> Result[List[Str], zones.ZoneError] {
  return Ok(["ends none"]) when event.start == null
  let finish = zones.event_end(source, event)?
  if let instants = zones.event_instants(source, event)? {
    return Ok([f"ends {shown(finish)}", f"instants {instants.start} {instants.end}"])
  }

  Ok([f"ends {shown(finish)}", "instants none"])
}

pure event_fields(source: calendar.Calendar, event: calendar.Event) -> List[Str] {
  let start = event.start
  let resolved = resolved_end(source, event) ?? { |error|
    [f"zone error {zones.describe(error)}"]
  }
  [
    f"uid {event.uid}",
    f"stamp {shown(event.stamp)}",
    if start != null { f"start {shown(start)}" } else { "start none" },
    end_text(event.end),
    @resolved,
  ]
}

pure report(input: Bytes) -> Result[Report, calendar.CalendarError] {
  let parsed = calendar.parse(input)?
  let method = calendar.property(parsed.components[0], "METHOD")? != null
  var fields = []
  var rebuilt: List[calendar.Component] = []
  for component in parsed.components {
    fields += [f"component {component.depth} {component.name.upper()}"]
    for line in component.properties {
      fields += property_fields(line)?
    }

    if component.name.upper() == "VEVENT" {
      let event = calendar.event(component, method:)?
      fields += event_fields(parsed, event)
      rebuilt += [calendar.event_component(event)?]
    } else {
      rebuilt += [component]
    }
  }

  Ok({fields: fields, copy: calendar.emit(parsed)?, rebuilt: calendar.emit(calendar.Calendar(rebuilt))?})
}

cli main(output: Path, ...inputs: List[Path]) [fs, error] {
  for input in inputs {
    let name = input.name()
    print f"file {name}"
    match report(input.read_bytes()?) {
      Err(error) => print f"error {calendar.describe(error)}"
      Ok(result) => {
        for field in result.fields {
          print $field
        }

        fp"{output}/{name}".write(result.copy)
        fp"{output}/typed-{name}".write(result.rebuilt)
      }
    }
  }
}
