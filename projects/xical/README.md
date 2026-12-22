# xical

Native XSH modules that read, check and write one bounded iCalendar file and
compute event times from it.

- `lines`: unfold CRLF continuations in octets, so a fold may split a UTF-8
  character, and fold at character boundaries to 75 octets.
- `content`: property names, parameters, RFC 5545 TEXT escapes and their
  serialization.
- `values`: DATE, DATE-TIME, DURATION and UTC-OFFSET. A time is `DateOnly`,
  `Floating`, `Utc` or `Zoned(TZID)`, and these never convert into each other.
- `calendar`: `parse` reads one VCALENDAR into its components in file order,
  `event` gives the typed view of a VEVENT, `emit` writes a calendar and
  `event_component` builds a VEVENT from typed values.
- `zones`: resolve a TZID from the calendar's own VTIMEZONE and compute the
  instants an event starts and ends at.
- `timezone` and `recurrence`: the earlier explicit-transition model.

```xsh
use calendar
use zones

cli main(input: Path) [fs, error] {
  guard let parsed = calendar.parse(input.read_bytes()?) else { |error|
    fail calendar.describe(error)
  }
  for component in parsed.components {
    continue when component.name.upper() != "VEVENT"
    guard let event = calendar.event(component) else { |error|
      fail calendar.describe(error)
    }
    guard let instants = zones.event_instants(parsed, event) else { |error|
      fail f"{event.uid}: {zones.describe(error)}"
    }
    print f"{event.uid} {instants.start} {instants.end}" when instants != null
  }
}
```

## Calendars

`parse` accepts one CRLF-terminated VCALENDAR of at most 1 MiB, 65,536 unfolded
lines, 4,096 components and 8 levels. It requires PRODID, `VERSION:2.0`, a
Gregorian CALSCALE when one is given, and in each VEVENT one UID, a UTC DTSTAMP
and one DTSTART (optional when the calendar has a METHOD). DTEND and DURATION
exclude each other, DTEND must match the form of DTSTART and follow it, and a
DATE event takes a DURATION of days or weeks only, so `PT0S` is refused. Emission
makes the same checks and refuses a calendar whose written form `parse` would find
too large or too long.

Unknown components, properties and parameters keep their names, order and raw
values, as do known ones this library does not interpret, such as RRULE, ATTENDEE
and VALARM. Emission may change where lines fold, the quotes around a parameter
value, and `begin`/`end` in lowercase. It changes nothing else.

Refused although RFC 5545 allows them: more than one VCALENDAR in a file, a
seconds value of 60, and a duration field above 2,147,483,647. Component types
other than VCALENDAR and VEVENT are checked for nesting only, and in a VEVENT only
the five properties named above are checked (see `PARITY.md`). RFC 6868 caret
escapes stay raw.

## Named zones

`zones.resolve` reads STANDARD and DAYLIGHT components with a floating DTSTART,
TZOFFSETFROM, TZOFFSETTO, RDATE and at most one RRULE of the form `FREQ=YEARLY`
with an optional BYMONTH, a BYDAY from 1 to 4 or -1 to -4, COUNT or a UTC UNTIL.
Every other rule part is `UnsupportedRule`, including BYMONTHDAY and a fifth
weekday. DTSTART must match its rule. From two days before the window on, each
TZOFFSETFROM must be the offset in force before it; earlier changes are not checked
for that. Two different changes at one instant are refused at any time up to the
end of the window. Properties a component should not have, such as EXDATE, are ignored.

A zone covers at most 31 UTC years and 64 changes, and a time outside its years
is `OutsideWindow`. A TZID without a VTIMEZONE in the same calendar is
`MissingZone`: neither the host's zones nor any tzdata release is consulted.

`event_instants` moves the local date by the weeks and days of a DURATION and
then adds hours, minutes and seconds as elapsed time. Floating and DATE events
have no instants.

## Earlier modules

The original raw API is preserved: `parse` still returns
`UnsupportedParameters` for a parameterized line and leaves escape sequences
raw. `parse_parameterized` returns unquoted parameter values in wire order while
keeping the property value as raw wire text.

The `timezone` and `recurrence` modules implement explicit-transition timezone
resolution and bounded timezone-aware daily, weekly and monthly recurrence
expansion. Timezones are explicit synthetic transition lists with
an initial UTC offset; no host clock, host timezone database or ambient zone
lookup is consulted. `timezone.utc_from_local` resolves a nonexistent local
time in a forward DST gap with the offset before the gap and resolves an
ambiguous local time in a backward fold to its first occurrence, matching RFC
5545 section 3.3.5. `recurrence.parse_rule` accepts
`FREQ=DAILY`/`WEEKLY`/`MONTHLY`, `COUNT`, `INTERVAL`, `BYDAY` (daily and weekly
only) and `WKST=MO`; `recurrence.expand` returns each occurrence's intended
local civil time and resolved UTC epoch seconds. Monthly expansion follows RFC
5545 section 3.3.10 by skipping impossible dates (for example, February 31 or
April 31) without counting them toward `COUNT`, and by handling DST gaps and
folds with the same rules as daily and weekly expansion.

`decode_text` decodes only the RFC 5545 escapes `\\`, `\,`, `\;`, `\n`, and `\N`;
other backslash sequences are rejected.

Temporal limits: civil years are bounded to 1 through 9999, timezone transitions
are capped at 64, and offsets must be within ±23:59:59 with strictly increasing
transition instants and contiguous from/to offsets. Rule text is capped at 1024
bytes, `COUNT` at 1024 and `INTERVAL` at 1024. `COUNT` is required so expansion
is finite, and `DTSTART` must match `BYDAY` when `BYDAY` is present because RFC
5545 marks an unsynchronized `DTSTART` undefined. Monthly rules require positive
`INTERVAL` and `COUNT` and reject `BYDAY` with `UnsupportedRule`; monthly
scanning is bounded by the count and the year 9999 limit. Integer rule fields
require strict decimal notation without leading zeros, and leap seconds are
rejected. Unsupported RRULE parts (`UNTIL`, `BYSETPOS`, `BYMONTH`, and others),
other frequencies, monthly `BYDAY` expansion and `WKST` values other than `MO`
are rejected. The recurrence module takes a rule, a start and a zone; it is not yet
connected to `calendar`, so RRULE, RDATE, EXDATE and RECURRENCE-ID in a VEVENT are
kept as written and not expanded.

From this directory, with the root's admitted tools on PATH:

```sh
export XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off
xsht check .
xsht lint .
xsht fmt --check .
xsh ../../dev/test.xsh
```

From the repository root, `dev/oracle xical` builds the pinned libical and compares
it with these modules. See `PARITY.md` for the cases and the disagreements.
