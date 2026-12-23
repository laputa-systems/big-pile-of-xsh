##! Print the occurrences the native modules find in generated calendars, for
##! comparison with libical by reference/occurrences.c. A case line holds a file
##! name and a window in UTC seconds.

use calendar
use occurrences

pure summary(component: calendar.Component) -> Str {
  for line in component.properties {
    return line.value when line.name == "SUMMARY"
  }

  ""
}

cli main(directory: Path, cases: Path) [fs, error] {
  var loaded = ""
  var parsed = calendar.Calendar([])
  var names = []
  for case in cases.lines()? {
    let fields = case.split(" ")
    if fields[0] != loaded {
      loaded = fields[0]
      guard let next = calendar.parse(fp"{directory}/{loaded}".read_bytes()?) else { |error|
        fail f"{loaded}: {calendar.describe(error)}"
      }
      parsed = next
      names = [summary(component) for component in parsed.components]
    }

    print $case
    match occurrences.expand(
      parsed,
      fields[1] as Int,
      fields[2] as Int,
      limit: occurrences.MAX_LIMIT,
    ) {
      Err(error) => print f"refused {occurrences.describe(error)}"
      Ok(found) => {
        for {component, start, end, wall} in found {
          print f"{names[component]} {start} {end} {wall}"
        }
      }
    }
  }
}
