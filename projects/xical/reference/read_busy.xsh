##! Writes the busy time of each calendar as a calendar with one VFREEBUSY, which
##! reference/freebusy.c reads back.

use busy
use calendar
use occurrences

cli main(from: Int, to: Int, output: Path, ...files: List[Path]) [fs, error] {
  for file in files {
    guard let source = calendar.parse(file.read_bytes()?) else { |error| fail calendar.describe(error) }
    guard let found = busy.find(source, from, to) else { |error| fail f"{file}: {occurrences.describe(error)}" }
    let made = busy.component(found, "busy", from, from, to)
    guard let text = calendar.emit(calendar.Calendar([source.components[0], made])) else { |error|
      fail calendar.describe(error)
    }
    (output / file.name()).write(text)
  }
}
