use calendar
use content
use lines
use timezone
use values

const PREFIX = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//xical//test//EN\r\n"

pure at(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> timezone.DateTime {
  {year, month, day, hour, minute, second}
}

pure read(text: Str) -> Result[calendar.Calendar, calendar.CalendarError] {
  calendar.parse(bytes.from_text(text))
}

pure parsed_ok(value: calendar.Calendar) -> Result[calendar.Calendar, calendar.CalendarError] {
  Ok(value)
}

# Component count, or -1 when the calendar is refused.
pure component_count(text: Str) -> Int {
  if let Ok(value) = read(text) { value.components.len() } else { -1 }
}

# Unfolded lines with uppercase component markers, or the empty string for bad framing.
pure unfolded(input: Bytes) -> Str {
  let logical = lines.logical_lines(input) ?? []
  let marked = [
    if line.upper().starts_with("BEGIN:") or line.upper().starts_with("END:") { line.upper() } else { line }
    for line in logical
  ]
  marked.join("\n")
}

test every_valid_fixture_is_written_back_line_for_line { |ctx|
  var files = 0
  for entry in fs.children(ctx.core_dir / p"fixtures/valid")? {
    let input = entry.path.read_bytes()?
    guard let parsed = calendar.parse(input) else { |error|
      fail f"{entry.name}: {calendar.describe(error)}"
    }
    let output = calendar.emit(parsed) ?? ""
    # Quotes around a parameter value that needs none are the only change.
    let original = unfolded(input).replace("\"Fold ed\"", with: "Fold ed")
    assert unfolded(bytes.from_text(output)) == original.replace("X-P=:", with: "X-P=\"\":")
    for physical in output.split("\r\n") {
      assert physical.byte_len() <= 75
    }

    assert calendar.parse(bytes.from_text(output)) == parsed_ok(parsed)
    files += 1
  }

  assert files == 14
}

test every_invalid_fixture_has_its_recorded_error { |ctx|
  let directory = ctx.core_dir / p"fixtures/invalid"
  var files = 0
  for row in (directory / "verdicts.txt").lines()? {
    continue when row.starts_with("#")
    let fields = row.fields()
    let name = fields[0]
    match calendar.parse(fp"{directory}/{name}.ics".read_bytes()?) {
      Ok(_) => fail f"{name} was accepted"
      Err(error) => assert f"{name} {calendar.describe(error)}" == f"{name} {fields[1]}"
    }

    files += 1
  }

  assert files == 103
}

# libical flags each of these. This library keeps the property in question uninterpreted.
test unchecked_fixtures_are_kept_as_written { |ctx|
  var files = 0
  for entry in fs.children(ctx.core_dir / p"fixtures/unchecked")? {
    let input = entry.path.read_bytes()?
    guard let parsed = calendar.parse(input) else { |error|
      fail f"{entry.name}: {calendar.describe(error)}"
    }
    assert bytes.from_text(calendar.emit(parsed) ?? "") == input
    files += 1
  }

  assert files == 6
}

test events_are_built_from_typed_values {
  let event = calendar.Event(
    uid: "a,b;c\\d",
    stamp: values.Time(values.Utc, at(2024, 1, 1, 0, 0, 0)),
    start: values.Time(values.DateOnly, at(2024, 2, 28, 0, 0, 0)),
    end: .Lasting(values.Span(negative: false, weeks: 0, days: 2, timed: false, hours: 0, minutes: 0, seconds: 0)),
    others: [{name: "SUMMARY", parameters: [], value: content.encode_text("One, two\nthree") ?? ""}],
    extensions: {DTSTART: [{name: "X-NOTE", values: ["a:b"]}]},
  )
  let root = calendar.Component(
    "VCALENDAR",
    0,
    [
      {name: "VERSION", parameters: [], value: "2.0"},
      {name: "PRODID", parameters: [], value: "-//xical//test//EN"},
    ],
  )
  guard let component = calendar.event_component(event) else { |error|
    fail calendar.describe(error)
  }
  let expected = PREFIX
    + "BEGIN:VEVENT\r\nUID:a\\,b\\;c\\\\d\r\nDTSTAMP:20240101T000000Z\r\n"
    + "DTSTART;VALUE=DATE;X-NOTE=\"a:b\":20240228\r\nDURATION:P2D\r\nSUMMARY:One\\, two\\nthree\r\n"
    + "END:VEVENT\r\nEND:VCALENDAR\r\n"
  assert (calendar.emit(calendar.Calendar([root, component])) ?? "") == expected
  let reread: Result[calendar.Event, calendar.CalendarError] = Ok(event)
  assert calendar.event(component) == reread
}

test emission_refuses_what_parsing_refuses {
  guard let parsed = read(
    PREFIX + "BEGIN:VEVENT\r\nUID:x\r\nDTSTAMP:20240101T000000Z\r\nDTSTART:20240101T000000\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n",
  ) else { |error|
    fail calendar.describe(error)
  }
  let root = parsed.components[0]
  let event = parsed.components[1]
  let misplaced = calendar.Component("VEVENT", 2, event.properties)
  assert calendar.emit(calendar.Calendar([root, misplaced])) == Err(calendar.InvalidStructure)
  assert calendar.emit(calendar.Calendar([event])) == Err(calendar.InvalidStructure)
  let injected = [
    content.ParameterizedLine(name: "SUMMARY", parameters: [], value: "a\r\nEND:VEVENT"),
    content.ParameterizedLine(name: "SUMMARY", parameters: [{name: "X-A", values: ["\"quoted\""]}], value: "a"),
    content.ParameterizedLine(name: "SUMMARY", parameters: [{name: "X-A", values: []}], value: "a"),
    content.ParameterizedLine(name: "BAD NAME", parameters: [], value: "a"),
  ]
  for line in injected {
    let changed = calendar.Component("VEVENT", 1, event.properties + [line])
    assert calendar.emit(calendar.Calendar([root, changed])) == Err(calendar.Line(lines.InvalidLine))
  }

  let marker = content.ParameterizedLine(name: "end", parameters: [], value: "VEVENT")
  let ended = calendar.Component("VEVENT", 1, event.properties + [marker])
  assert calendar.emit(calendar.Calendar([root, ended])) == Err(calendar.InvalidStructure)
}

test emission_stays_within_the_limits_of_parsing {
  let head = PREFIX + "BEGIN:VEVENT\r\nUID:x\r\nDTSTAMP:20240101T000000Z\r\nDTSTART:20240101T000000\r\n"
  let tail = "END:VEVENT\r\nEND:VCALENDAR\r\n"
  # Folding adds three octets to every 74, which takes this line over 1 MiB.
  guard let long = read(head + "DESCRIPTION:" + "a".repeat(1040000)? + "\r\n" + tail) else { |error|
    fail calendar.describe(error)
  }
  assert calendar.emit(long) == Err(calendar.Line(lines.TooLarge))
  # PREFIX, the event's four lines and the three END and BEGIN lines leave 65,527.
  guard let full = read(head + "X-A:\r\n".repeat(65527)? + tail) else { |error|
    fail calendar.describe(error)
  }
  let text = calendar.emit(full) ?? ""
  assert read(text) == parsed_ok(full)
  var more = full.components
  more[1].properties += [content.ParameterizedLine(name: "X-A", parameters: [], value: "")]
  assert calendar.emit(calendar.Calendar(more)) == Err(calendar.TooManyLines)
}

test nesting_and_size_are_bounded {
  let open = [f"BEGIN:X-LEVEL{n}\r\n" for n in range(1, 8)].join("")
  let close = [f"END:X-LEVEL{8 - n}\r\n" for n in range(1, 8)].join("")
  assert component_count(PREFIX + open + close + "END:VCALENDAR\r\n") == 8
  let deeper = open + "BEGIN:X-DEEPEST\r\nEND:X-DEEPEST\r\n" + close
  assert read(PREFIX + deeper + "END:VCALENDAR\r\n") == Err(calendar.TooDeep)
  let empty = "BEGIN:X-A\r\nEND:X-A\r\n"
  assert component_count(PREFIX + empty.repeat(4095)? + "END:VCALENDAR\r\n") == 4096
  assert read(PREFIX + empty.repeat(4096)? + "END:VCALENDAR\r\n") == Err(calendar.TooManyComponents)
  assert read(PREFIX + "X-A:\r\n".repeat(65536)? + "END:VCALENDAR\r\n") == Err(calendar.TooManyLines)
  assert read("a".repeat(1048575)? + "\r\n") == Err(calendar.Line(lines.TooLarge))
}
