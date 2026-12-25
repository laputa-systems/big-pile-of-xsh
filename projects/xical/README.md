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
- `rules`: parse an RRULE and compute the days each of its periods selects.
- `occurrences`: expand the events of a calendar within a window of UTC time.
- `busy`: the busy and tentative time of a calendar within a window, and a VFREEBUSY
  component that states it.
- `tzif`: read a compiled tzdata zone and write it as a VTIMEZONE.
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

A zone covers at most 31 UTC years and 128 changes, and a time outside its years
is `OutsideWindow`. `zones.definitions` reads the TZIDs of a calendar once, and
`resolve_defined` takes them, for a caller that resolves many zones. A TZID without a
VTIMEZONE in the same calendar is
`MissingZone`: `zones` consults neither the host's zones nor any tzdata release.

`tzif.complete(calendar, directory, last_year)` adds the missing definitions from a directory
of compiled zones that the caller names, such as `/usr/share/zoneinfo` or an unpacked tzdata
release. It lists every change in the years the calendar uses the zone, for recurring events
through `last_year`, so the result says nothing of other years. `fixtures/zoneinfo` holds two
zones of the pinned release for the tests. A zone the directory lacks is `Missing`, and a damaged file is `Damaged`.

`event_instants` moves the local date by the weeks and days of a DURATION and
then adds hours, minutes and seconds as elapsed time. Floating and DATE events
have no instants.

## Occurrences

`occurrences.expand(source, from, to, limit)` returns every occurrence of the
calendar's events that overlaps the UTC seconds from `from` up to but not including
`to`, ordered by start. Each has the index of its component, its UTC start and end,
and its start as local time in the zone of DTSTART, also for an RDATE written in another
zone. Times of DATE and floating events are counted as if they were UTC; the
component's DTSTART says which kind it is.

- RRULE: `FREQ` DAILY, WEEKLY, MONTHLY or YEARLY with INTERVAL, COUNT or UNTIL,
  WKST, BYMONTH, BYMONTHDAY, BYDAY with or without ordinals, and BYSETPOS.
- RDATE and EXDATE, also lists and in a zone other than DTSTART's.
- RECURRENCE-ID events replace the instance they name. Cancelled events and
  instances are left out. A cancelled event must still be one this library can read,
  but its rule is not expanded, so an endless one counts towards no limit and a
  DTSTART its rule does not give is not noticed. An override that is not cancelled
  itself stays when its event is.
- DTEND gives every instance the same exact length; DURATION moves the local date by
  its days first, then adds elapsed time. The days of an RDATE in UTC have 24 hours.
- A rule instance at a local time its zone skips is left out and not counted. A
  DTSTART or RDATE at such a time uses the offset before the gap.

Refused with an error that names the event: BYHOUR, BYMINUTE, BYSECOND, BYWEEKNO,
BYYEARDAY, RSCALE, SKIP and FREQ below DAILY; BYMONTHDAY in a yearly rule without
BYMONTH, which can be read in two ways; combinations section 3.3.10 forbids; a DTSTART its rule does
not give; a second RRULE; EXRULE; RDATE periods; an EXDATE, RDATE or RECURRENCE-ID of another value
type than DTSTART; RANGE; an override with an RRULE or RDATE; two events or two
overrides that claim the same place; and events longer than 3,660 days, counting the
days and the time of a DURATION together. Also refused although RFC 5545 allows them:
INTERVAL above 1,024 and COUNT above 999,999 (`rule-limit`), an UNTIL before DTSTART,
numbers in a rule with more than six digits because of leading zeros, and rule text over
1,024 octets (all `invalid-rule`). One refused
event refuses the calendar. An override whose original instance does not exist is kept
at its own time. VTODO and VJOURNAL are ignored.

A call returns at most `limit` occurrences (10,000 by default, 100,000 at most) and
examines at most 200,000 days, weeks, months or years. Without COUNT it starts near
the window; with COUNT it counts from DTSTART.

The changes of a zone are computed from the year before the first time that names it to
11 years after the last such time or the end of the window, whichever is later; the RDATEs
of an event that starts in the zone count too. That span may be 248 years. It is resolved in
steps of 31 years with at most 128 changes each, so a zone with four changes a year fits,
as Morocco has, and one with more may be refused as `too-many-transitions`. Changes must be at least two days apart.

`fixtures/agenda.xsh` prints an agenda. In this directory:

```sh
xsh fixtures/agenda.xsh fixtures/agenda.ics 2024-02-28 2024-03-18
xsh fixtures/agenda.xsh fixtures/agenda.ics 2024-02-28 2024-03-18 --free-busy
xsh fixtures/agenda.xsh FILE 2024-02-28 2024-03-18 --zoneinfo /usr/share/zoneinfo
```

`--zoneinfo` is for a file that names a zone without defining it.

## Free and busy time

`busy.find(source, from, to)` joins the occurrences of a window into periods that neither
overlap nor touch. Transparent and cancelled events and those without a length take no time.
Events with `STATUS:TENTATIVE` are listed apart and may lie inside a busy period.
`busy.component` writes the result as a VFREEBUSY; its UID and DTSTAMP come from the caller.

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
are capped at 128, and offsets must be within ±23:59:59 with strictly increasing
transition instants and contiguous from/to offsets. Rule text is capped at 1024
bytes, `COUNT` at 1024 and `INTERVAL` at 1024. `COUNT` is required so expansion
is finite, and `DTSTART` must match `BYDAY` when `BYDAY` is present because RFC
5545 marks an unsynchronized `DTSTART` undefined. Monthly rules require positive
`INTERVAL` and `COUNT` and reject `BYDAY` with `UnsupportedRule`; monthly
scanning is bounded by the count and the year 9999 limit. Integer rule fields
require strict decimal notation without leading zeros, and leap seconds are
rejected. Unsupported RRULE parts (`UNTIL`, `BYSETPOS`, `BYMONTH`, and others),
other frequencies, monthly `BYDAY` expansion and `WKST` values other than `MO`
are rejected. The recurrence module takes a rule, a start and a zone and knows nothing of
`calendar`; for the events of a calendar use `occurrences`.

From this directory, with the root's admitted tools on PATH:

```sh
export XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off
xsht check .
xsht lint .
xsht fmt --check .
xsh ../../dev/test.xsh
```

From the repository root, `dev/oracle xical` builds the pinned libical and compares
it with these modules, and the zones of the pinned tzdata release with Python's reader. See
`PARITY.md` for the cases and the disagreements.
