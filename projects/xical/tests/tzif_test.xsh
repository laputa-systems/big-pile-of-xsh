use calendar
use occurrences
use timezone
use tzif
use zones

const HEAD = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//xical//test//EN\r\n"

const ZEROS = b"\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0"

pure source(components: Str) -> calendar.Calendar {
  calendar.parse(bytes.from_text(HEAD + components + "END:VCALENDAR\r\n")) ?? calendar.Calendar([])
}

pure event(start: Str, uid = "one") -> Str {
  f"BEGIN:VEVENT\r\nUID:{uid}\r\nDTSTAMP:20240101T000000Z\r\n{start}\r\nEND:VEVENT\r\n"
}

pure civil(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> timezone.DateTime {
  {year, month, day, hour, minute, second: 0}
}

pure refusal(data: Bytes) -> Str {
  match tzif.parse(data) {
    Ok(_) => "read"
    Err(error) => tzif.describe(error)
  }
}

# The error of asking for a zone by name, from the files in fixtures/zoneinfo.
proc missing(name: Str, directory: Path) -> Str {
  match tzif.complete(source(event(f"DTSTART;TZID={name}:20240105T090000")), directory, 2025) {
    Ok(_) => "found"
    Err(error) => tzif.describe(error)
  }
}

# Two header counts, then the parts of a file with 64-bit times.
pure compiled(changes: List[Int], kinds: List[List[Int]], names: Bytes, rule: Str) -> Result[Bytes] {
  let header = [
    b"TZif2",
    ZEROS,
    @[bytes.pack_be(count, 4)? for count in [0, 0, 0, 0, 0, 0]],
    b"TZif2",
    ZEROS,
    @[bytes.pack_be(count, 4)? for count in [0, 0, 0, changes.len(), kinds.len(), names.len()]],
  ]
  let times = [bytes.pack_be(at, 8)? for at in changes]
  let after = [bytes.pack_be(i % kinds.len(), 1)? for i in range(changes.len())]
  let types = [
    bytes.concat([bytes.pack_be(kind[0], 4)?, bytes.pack_be(kind[1], 1)?, bytes.pack_be(kind[2], 1)?])
    for kind in kinds
  ]
  Ok(bytes.concat([@header, @times, @after, @types, names, bytes.from_text(f"\n{rule}\n")]))
}

test a_zone_file_gives_local_times { |ctx|
  let data = (ctx.core_dir / p"fixtures/zoneinfo/America/New_York").read_bytes()?
  guard let file = tzif.parse(data) else { fail "the zone is not read" }
  assert file.rule == "EST5EDT,M3.2.0,M11.1.0"
  guard let made = tzif.definition("America/New_York", file, 1965, 2050) else { fail "no definition" }
  let calendar = calendar.Calendar([@source(event("DTSTART:20240101T000000Z")).components, @made])
  guard let old = zones.resolve(calendar, "America/New_York", 1965, 1990) else { fail "not resolved" }
  guard let new = zones.resolve(calendar, "America/New_York", 2020, 2050) else { fail "not resolved" }
  # 1974 had daylight time from January 6, and 2045 follows the rule at the end of the file.
  assert (zones.instant(old, civil(1974, 1, 10, 12, 0)) ?? 0) == 127065600
  assert (zones.instant(old, civil(1973, 1, 10, 12, 0)) ?? 0) == 95533200
  assert (zones.instant(new, civil(2045, 7, 1, 12, 0)) ?? 0) == 2382537600
  assert (zones.instant(new, civil(2045, 12, 1, 12, 0)) ?? 0) == 2395760400
}

# Irish law calls summer time standard and winter time daylight saving.
test a_zone_may_save_time_in_winter { |ctx|
  let data = (ctx.core_dir / p"fixtures/zoneinfo/Europe/Dublin").read_bytes()?
  guard let made = tzif.definition("Europe/Dublin", tzif.parse(data)?, 2030, 2031) else { fail "no definition" }
  let names = [
    component.name + " " + line.value
    for component in made
    for line in component.properties
    if line.name == "TZNAME"
  ]
  assert "DAYLIGHT GMT" in names and "STANDARD IST" in names
}

test missing_zones_come_from_the_directory { |ctx|
  let directory = ctx.core_dir / p"fixtures/zoneinfo"
  let text = event("DTSTART;TZID=America/New_York:20240308T090000\r\nRRULE:FREQ=DAILY;COUNT=4")
    + event("DTSTART;TZID=Europe/Dublin:20240330T090000\r\nRDATE;TZID=Europe/Dublin:20240331T090000", uid: "two")
  let before = source(text)
  let bare = occurrences.expand(before, 1704067200, 1735689600)
  assert bare is Err(_)
  guard let whole = tzif.complete(before, directory, 2024) else { fail "a zone is missing" }
  guard let written = calendar.emit(whole) else { fail "not written" }
  guard let again = calendar.parse(bytes.from_text(written)) else { fail "not read" }
  guard let found = occurrences.expand(again, 1704067200, 1735689600) else { |error|
    fail occurrences.describe(error)
  }
  assert [one.start for one in found] == [1709906400, 1709992800, 1710075600, 1710162000, 1711789200, 1711872000]
  # A zone that the calendar defines is left alone.
  guard let same = tzif.complete(whole, p"/nonexistent", 2024) else { |error| fail tzif.describe(error) }
  assert same == whole
}

test unknown_zones_are_named { |ctx|
  let directory = ctx.core_dir / p"fixtures/zoneinfo"
  assert missing("Europe/Dublin", directory) == "found"
  assert missing("Europe/Nowhere", directory) == "unknown-zone:Europe/Nowhere"
  assert missing("Europe", directory) == "unknown-zone:Europe"
  assert missing("../zoneinfo/Europe/Dublin", directory) == "unknown-zone:../zoneinfo/Europe/Dublin"
  assert missing((directory / p"Europe/Dublin").display(), directory).starts_with("unknown-zone:/")
}

test damaged_files_are_refused { |ctx|
  let data = (ctx.core_dir / p"fixtures/zoneinfo/Europe/Dublin").read_bytes()?
  assert refusal(data) == "read"
  assert refusal(b"") == "damaged-zone-file:no TZif header"
  # No beginning of a file is one itself.
  assert [n for n in range(data.len()) if refusal(data[0..n]) == "read"].is_empty()

  let one = [[3600, 0, 0]]
  let good = compiled([], one, b"AAA\0", "AAA-1")?
  assert refusal(good) == "read"
  assert refusal(compiled([], [], b"AAA\0", "AAA-1")?) == "damaged-zone-file:no local time type"
  assert refusal(compiled([5, 5], one, b"AAA\0", "AAA-1")?) == "damaged-zone-file:changes out of order"
  assert refusal(compiled([], [[86400, 0, 0]], b"AAA\0", "AAA-1")?) == "damaged-zone-file:an offset of a day or more"
}

test rules_may_count_days_of_the_year {
  let kinds = [[0, 0, 0], [3600, 1, 4]]
  let names = b"AAA\0BBB\0"
  let julian = tzif.parse(compiled([], kinds, names, "AAA0BBB,J60/0,J300/0")?)?
  let counted = tzif.parse(compiled([], kinds, names, "AAA0BBB,59/0,299/0")?)?
  # Day J60 is March 1 also in 2024, and day 59 from 0 is February 29 there.
  let march = [change.at for change in tzif.changes(julian, 2024)? if change.to.dst][-2]
  let february = [change.at for change in tzif.changes(counted, 2024)? if change.to.dst][-2]
  assert march == 1709251200 and february == 1709164800
  assert tzif.changes(tzif.parse(compiled([], kinds, names, "AAA0BBB")?)?, 2024) is Err(_)
}
