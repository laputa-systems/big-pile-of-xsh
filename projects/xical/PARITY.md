# Parity and qualification

**Accepted 2026-12-25 on XSH `93f6b993`; from here on maintained on demand.** Core: every row below. Local use: `fixtures/agenda.xsh` prints an agenda or the free and busy time of a file. Limits: See [what stays out](#what-stays-out).

The initial denominator is RFC 5545 content lines and VCALENDAR/VEVENT with
parameters, TEXT escapes, UTC/date-only/floating values and finite recurrence;
named zones, tzdata and free/busy are required in I2. Every required row below is done and
compared with libical or, for the tzdata release, with Python's own reader. I0 froze the
recurrence fields at those of the recurrence row; the rest is listed under
[what stays out](#what-stays-out).

| Requirement | Status and evidence |
| --- | --- |
| CRLF unfolding and 75-octet UTF-8 folding | Unfolding works on octets, so a fold inside a UTF-8 character is read. Every emitted physical line of the valid fixtures is at most 75 octets, and libical reads the emitted files as it reads the originals. libical folds at other places, so folded bytes are not compared. |
| Parameter-free content name/value | Native test uses SUMMARY from RFC 5545 section 3.6.1; raw values retain colons and escapes. Names accept ASCII letters, digits and hyphens. |
| Bounded parameters and TEXT escapes | Additive `parse_parameterized` parses semicolon-separated parameters with comma-separated values, unquotes quoted values, treats quoted `;`, `:` and `,` as data, and rejects malformed syntax with `InvalidLine`. `decode_text` decodes RFC 5545 `\\`, `\,`, `\;`, `\n` and `\N` and rejects other escapes. The original raw `parse`/`serialize` API is unchanged. `serialize_parameterized` quotes a parameter value only where needed. Limit: no RFC 6868 caret decoding. |
| VCALENDAR and VEVENT parse and emit | `calendar.parse`, `event`, `emit` and `event_component`. The 14 files in `fixtures/valid` cover DATE, floating, UTC and TZID starts, DTEND, DURATION and neither, METHOD without DTSTART, lowercase names, attendee parameters, TEXT escapes, folds, and unknown properties, parameters and nested components. The 103 files in `fixtures/invalid`, five of them unsupported instead of invalid, are each refused with the error named in `verdicts.txt`. |
| Named zones from VTIMEZONE | `zones.resolve`, `instant`, `local`, `event_end` and `event_instants` for yearly rules, UNTIL, COUNT, RDATE and single onsets, in windows of at most 31 years. |
| Named zones from tzdata | `tzif.parse`, `changes`, `definition` and `complete`. All 597 zones of the pinned release 2026f, 344 of them distinct, were written as VTIMEZONEs for six windows between 1905 and 2100 and resolved again. Compared below. |
| Free and busy time | `busy.find` and `busy.component`. Compared with libical on 150 calendars in three windows, below. |
| Recurrence sets | `occurrences.expand`: daily to yearly RRULE with COUNT, UNTIL, INTERVAL, WKST, BYMONTH, BYMONTHDAY, BYDAY and BYSETPOS, RDATE, EXDATE, RECURRENCE-ID and cancelled instances, for DATE, floating, UTC and VTIMEZONE starts in a UTC window. Compared below. Missing, and refused by name: times of day in rules, BYWEEKNO, BYYEARDAY, rules below DAILY, RSCALE, RDATE periods and RANGE. |
| Earlier recurrence modules | Additive `timezone` and `recurrence` modules implement explicit-transition timezone resolution and bounded timezone-aware daily, weekly and monthly expansion: required COUNT, INTERVAL, daily/weekly BYDAY with WKST=MO, leap days including 2000 and the nonleap 2100 century boundary, DST gaps (offset before the gap), DST folds (first occurrence) and explicit rejects for unsupported or unsynchronized rules. Monthly expansion skips impossible dates such as the 31st in short months and February 29 in nonleap years without counting them toward COUNT, per RFC 5545 section 3.3.10, and rejects monthly BYDAY with `UnsupportedRule`. |
| libical differential and timezone fixtures | `dev/oracle xical` matched 174,726 occurrences of generated recurring events, 1,025 parsed fields and both emitted copies of the 14 valid files, the verdicts on 103 invalid files and 6 unchecked ones, and 31,351 converted times in 9 VTIMEZONE definitions. Pinned libical matched 11 serialized content-line cases, including quoted delimiters, multivalued and empty parameters and TEXT escapes, and rejected 5 malformed cases. It also matched 18 synthetic VTIMEZONE recurrence cases with 67 occurrences, including 9 monthly cases covering a 31st, a 30th, nonleap February 29, leap-day intervals across 2024-2032 and the 2096-2104 century boundary, monthly intervals and DST gap/fold transitions. |
| Bounded resources and performance | Content inputs over 1 MiB are rejected by framing, parsing, parameter parsing and TEXT decoding. Recurrence rejects rule text over 1024 bytes, more than 128 timezone transitions, and COUNT or INTERVAL over 1024, and requires COUNT for a finite result. Monthly expansion bounds scanning by COUNT and the civil year range. Calendars are bounded in octets, lines, components and depth, zones in years, changes and RDATE values. One measurement is recorded below; no scaling study. |

`xsht api module:time` exposes clock and calendar conversion, and
`time.to_calendar` offers host-local or UTC conversion.
Streaming input has not been probed. The `timezone`, `zones`, `rules`, `occurrences` and
`recurrence` modules are pure functions over bounded Gregorian fields and
explicit transitions and do not use the `time` module or host zone data. `tzif.complete`
reads zone files only from the directory it is given. No XSH producer defect is claimed here.

## What stays out

| Left out | Why |
| --- | --- |
| BYHOUR, BYMINUTE, BYSECOND, BYWEEKNO, BYYEARDAY, FREQ below DAILY, RDATE periods, RANGE | Not among the fields I0 froze. Each is refused by name. |
| RSCALE and SKIP (RFC 7529), EXRULE | A later extension and a property RFC 5545 deprecates. Refused by name. |
| VTODO, VJOURNAL, VALARM times, iTIP scheduling | The denominator is VEVENT. Other components are kept as read. |
| RFC 6868 caret escapes | An extension; the text stays raw. |
| Leap seconds | Refused in times. The pinned zone files hold none. |
| Accounts, servers, a daemon | Excluded by the roadmap. |

## tzdata comparison

`dev/oracle xical` downloads the pinned `tzdata` wheel, which holds the compiled files of IANA
release 2026f. `reference/tzdata.py` gives each distinct zone to `tzif`, which writes a
VTIMEZONE for each of six windows of about 30 years. `zones` resolves it, as it would one from a
file, and converts times around each change and between them. Python's `zoneinfo`, which reads the
same files with its own code and evaluates their rules itself, gives the expected offsets. All
204,510 agree. The run also finds every change by scanning, so a change that `tzif` missed would show.
The two zone files in `fixtures/zoneinfo` must equal those of the release.

Every change is listed as its own component, because some rules have no short form in RFC 5545. Before
this, 64 changes were allowed in 31 years; Morocco has four a year, so the limit is now 128.

## Free and busy comparison

`reference/freebusy.py` writes 150 calendars with a fixed seed: recurring and single events in
UTC, in New York and as dates, with every STATUS and TRANSP. `busy` writes a VFREEBUSY for each in
three windows: two years, some weeks, and a day whose clocks change. libical reads those files, and
its periods must equal the ones `reference/freebusy.c` joins from libical's own occurrences.
libical's `icalcomponent_is_busy` counts a tentative event as free. RFC 5545 gives FBTYPE a value
for it, BUSY-TENTATIVE, so the program reads STATUS and TRANSP itself.

## Calendar comparison

`reference/check.c` includes `calendar.c` and `zones.c` and runs them after its own
content-line cases, so `dev/oracle xical` needs no other step. It starts the native
scripts `read_calendars.xsh` and `convert_times.xsh` and compares their output.

For each valid file libical and the native modules print the same list: every
component with its depth, every property with its parameters and value or decoded
text, and for each VEVENT the UID, DTSTAMP, DTSTART, DTEND or DURATION as typed
fields, the end and the UTC instants. The native side also writes the file twice,
once as parsed and once with each VEVENT rebuilt from typed values. libical must
accept both copies and serialize the first exactly as it serializes the original;
the second must match with the properties of a component in any order.

For the zones libical finds every offset change by scanning, then samples 12 UTC
times around each and one about every 23 days. Each is converted to local time, and
the local time back to UTC.

The comparison sets libical to keep unregistered names, because by default it
replaces such a property with an error and loses it.

### Where libical and RFC 5545 disagree

These modules follow RFC 5545. The comparison asserts each of these except the
skipped end times, which it converts to a time the zone has before comparing.

- **Invalid input.** libical accepts 56 of the 103 files in `fixtures/invalid` without
  recording an error. 53 of those break the RFC 5545 section that `verdicts.txt`
  names. The other three are valid or versioned input that only this library
  refuses, as unsupported.
  Among them are February 30, hour 24, a UTC time with a TZID, a DATE value
  without `VALUE=DATE`, `PT1H30S`, `P1W2D`,
  `PT0S` for a DATE event, `P`, a missing UID, DTSTAMP or DTSTART,
  DTEND equal to DTSTART, a mismatched END and bare line feeds. The restriction
  check of libical is included. Its message about VLOCATION is ignored, since it
  appears for every VALARM without PROXIMITY.
- **Unchecked properties.** libical flags these and this library keeps them as
  written, because it reads only UID, DTSTAMP, DTSTART, DTEND and DURATION in a
  VEVENT and reads a VTIMEZONE only when an event needs it. RFC 5545 forbids all of
  them: a repeated SUMMARY, `SEQUENCE:abc`, `RRULE:FREQ=NEVER`, `UID;VALUE=DATE:x`, a
  VTIMEZONE without a TZID, and EXDATE in a STANDARD component, which `zones` ignores.
  The files are in `fixtures/unchecked`; the comparison requires both answers. The
  list holds what a review found, not every such property.
- **Repeated end times.** When the exact end of a DURATION falls in the second
  pass of a repeated hour, libical keeps the local time only and resolves it to
  the first pass. `20241103T013000` plus `PT30M` then ends 30 minutes before it
  starts. Four events in `offset_changes.ics` show it. Section 3.3.6 makes the
  time part exact, so the expected instants add it to the instant libical gives
  for the days.
- **Skipped end times.** libical writes `20240310T013000` plus `PT1H` as 02:30,
  which that zone skips; the native result is 03:30, the same instant.
- **The first change of a zone.** Where a zone's first onset turns the clock back,
  libical takes the second occurrence of a repeated local time. Section 3.3.5
  requires the first, which libical does use at later onsets. Four samples in
  XICAL/South differ by exactly the 30-minute fold.

Also seen while preparing the fixtures and left out of them: libical emits
`PT1H0M30S` as `PT1H30S`, outside the grammar; writes an X- value with its commas
unescaped, so that reading it again splits it; replaces the text of a known
REQUEST-STATUS code with its own; and moves VTIMEZONE components to the front in
reverse order.

### One measurement

A synthetic file of 3,000 events (774,859 octets) on the shared 4-core Linux x86_64
cloud machine with XSH `fefd5975`, three runs: 1.5 to 2.0 s to parse and validate,
1.05 to 1.17 s to emit, 38.7 MB peak RSS. The pinned libical in its Release
build took 24 to 26 ms and 8 to 11 ms for its parse and emit, which
check less. Converting 67,317 sample times took 16.7 s, about 0.25 ms each, most of it
validating the transition list again on every call.

## Occurrence comparison

`reference/occurrences.c` runs inside `check.c`, so `dev/oracle xical` includes it. It
combines 84 rules, six kinds of start (two zones at times that are skipped or
repeated once a year, UTC, DATE and floating), four start dates and three endings
(none, COUNT, UNTIL on or just before an instance). It adds DTEND, DURATION, EXDATE,
RDATE, moved instances and cancelled ones to some events in a fixed pattern. Most
events are expanded over 2024 and 2025; monthly and yearly rules also over 2095 to
2105, across the nonleap 2100; a third of the rules through 48 windows of one second
to one week around clock changes. The agenda fixture is the last calendar.
The native start, end, local start in DTSTART's zone and order of each occurrence must
equal the expected list.

The last nine calendars of the grid take each rule and kind of start twice more, with
an RDATE that holds a list of three or four values and mostly an EXDATE that holds up to three. For zoned
and UTC events both are written in another of the two zones or UTC. The EXDATE names
instances of the rule; the RDATE names clock changes of its own zone, one instance, and
one value twice. That is 6,431 values in lists, 1,669 EXDATE values in another zone than
DTSTART, and 2,410 occurrences from such an RDATE. libical converts them.

DTSTART is always an instance of its rule, so 156 combinations without one before
2106, such as June 31, are not written. The run compared 174,726 occurrences:
10,913 events in 62 calendars, 23,046 expansions in 109 windows. One calendar
accounts for half of the expansions, because it is expanded 48 times.

Every expected time comes from libical, but the list is not always what
`icalcomponent_foreach_recurrence` returns, because that differs from RFC 5545 in
places. Those are corrected from other libical calls, and the comparison fails if the
function disagrees with the corrected list for an event that meets none of the causes
below. (The native result must equal the corrected list always.) It agreed without
correction for 20,992 of the 23,046 expansions.

- **Skipped times (643 expansions).** Section 3.3.10 says a rule instance at a
  nonexistent local time is ignored and not counted. libical keeps it, moved past the gap,
  and counts it. The expected list drops it and takes COUNT instances from the
  rest. The older `recurrence` module does what libical does.
- **RDATE with a TZID or without a length (1,393).** The function reads the TZID as
  UTC, and gives an RDATE instance of an event without a length an end at the epoch.
  The expected list takes the time from the property, where libical reads it right.
- **Repeated end times (18).** As described above for single events.
- **Events without a length at the start of a window** are left out by libical. The
  function is asked from one second earlier instead.
- **RECURRENCE-ID.** libical does not apply it. The comparison removes the named
  instance and adds the override, both with times from libical.

Nineteen more calendars hold events this library refuses. libical finds occurrences
of 18 of them; both answers are asserted. Among them:

- `FREQ=YEARLY;BYMONTHDAY=5,20` without BYMONTH: libical takes DTSTART's month only.
  Section 3.3.10 supports that, since missing information comes from DTSTART, and
  also every month, since its table says BYMONTHDAY expands a year.
- A DTSTART its rule does not give: undefined by section 3.8.5.3. libical leaves
  DTSTART out.
- A DATE in UNTIL or EXDATE for a DATE-TIME event: libical compares UNTIL as midnight
  and removes the whole day. Section 3.3.10 requires equal types for UNTIL.
- An ordinal in a weekly BYDAY and a lone BYSETPOS: both forbidden; libical ignores
  them. Of two RRULE properties it uses the first.

- An UNTIL before DTSTART: libical returns no occurrence. RFC 5545 does not forbid it.

COUNT=1000000, INTERVAL=1025 and above, and a DURATION whose days and hours together
exceed 3,660 days are valid. libical expands them and this library refuses them as over
its limits. BYHOUR, BYMINUTE, BYSECOND, BYWEEKNO, BYYEARDAY, HOURLY rules, RDATE periods, EXRULE and
RANGE are in the same list and are left out of this library, not disputes.

### Three questions the text leaves open

The last calendar of the grid holds an event for each, with these answers.

- **An override of a cancelled event** that is not cancelled itself is kept. RFC 5545
  defines CANCELLED for the component that carries it and says nothing of the others
  with its UID. libical does not settle it: it links no overrides,
  `icalcomponent_foreach_recurrence` does not read STATUS, and
  `icalcomponent_is_busy` reads that of one component.
- **P1D on an RDATE in UTC** when DTSTART is zoned is 24 hours, even across a clock
  change of DTSTART's zone; the same instant written with the TZID gets the local day.
  `icalcomponent_foreach_recurrence` agrees for the UTC values. Section 3.3.6 makes a day depend
  on the time scale's discontinuities, and UTC has none, but section 3.8.5.2 does not say
  whose scale counts. An application that writes local days in UTC gets an end an hour off.
- **BYSETPOS when a candidate's time is skipped** counts the candidate. The second Sunday
  at 02:30 in March 2024 is March 10, which has no 02:30, so March gets no instance; March
  17 does not move up, and it stays the third. libical counts the same way, and then moves
  the skipped time instead of dropping it. Section 3.3.10 says such an instance is ignored
  but not whether that comes before BYSETPOS, so the other reading is possible.

Not compared: a zone whose first change is inside the events' years, where libical
resolves the repeated hour differently (see above), and rules past 2105.

### Cost of expansion

Instructions counted by callgrind with XSH `fefd5975` on x86_64, running
`fixtures/expand.xsh` from this directory. Starting the script and compiling its modules takes
about 380 M of each figure.

| Run | Instructions | For each |
| --- | ---: | ---: |
| `daily 10000`: one daily event in a zone, 10,000 occurrences | 869 M | 48,900 an occurrence |
| `yearly 100`: the first Friday of 100 years, zone included | 516 M | 1.36 M a year |
| `events 1000`: 1,000 weekly events, 9,000 occurrences | 7,729 M | 4.23 M an event, without the parse |
| `parse 1000`: build and parse that calendar only | 3,494 M | 3.11 M an event |

A calendar of 100, 300 and 600 zones, each with one event 224 years before the window and so
resolved over eight steps, takes 2,261 M, 6,089 M and 11,830 M with its parse: 19 M a zone. Searching
the calendar again for every step took 16,267 M for 100 zones.

On a loaded machine, so only indicative: 0.60 s for `daily 10000` and 1.99 s for
`events 1000`, of which 1.07 s is parsing; peak RSS 36 to 40 MB. Selecting days in
batches of 64 periods, and fewer calls and passes for each occurrence, cut the daily run
from 131,000 to 48,900 instructions an occurrence (FB-20).

## Content lines and recurrence

The pinned libical C library parsed and reserialized 11 content-line cases byte
for byte and rejected the 5 malformed cases exercised by `reference/check.c`.
The cases cover parameter-free properties, `VALUE=DATE`, quoted parameter
delimiters, multivalued and empty parameters, an unquoted parameter with a
space, and RFC 5545 TEXT escapes including UTF-8 text. Configure the source
archive using CMake and Ninja with LIBICAL_GOBJECT_INTROSPECTION,
LIBICAL_GLIB_BUILD_DOCS and LIBICAL_GLIB disabled, then build target ical. With ref set to the absolute
build directory under the source tree, and the pinned `xsh` on PATH, run in an empty
directory with `lane` set to the absolute path of this one

```sh
cc -I"$ref/src/libical" -I"$ref/../src/libical" "$lane/reference/check.c" -L"$ref/lib" -Wl,-rpath,"$ref/lib" -lical -o check-ical
./check-ical
cc -I"$ref/src/libical" -I"$ref/../src/libical" "$lane/reference/recurrence.c" -L"$ref/lib" -Wl,-rpath,"$ref/lib" -lical -o recurrence-check
./recurrence-check
```

`reference/recurrence.c` is a dev-only synthetic fixture, not a production
import. Its `XICAL/Synthetic` VTIMEZONE declares explicit 2024-03-10 02:00
spring-forward (`-0500` to `-0400`) and 2024-11-03 02:00 fall-back (`-0400` to
`-0500`) transitions without using host tzdata. The eighteen cases cover daily
expansion across the spring gap and fall fold, weekly `INTERVAL`/`BYDAY`,
daily `BYDAY` filtering, 2024 leap day and 2023 nonleap February, weekly leap
Thursday, weekly plain interval, daily interval, monthly expansion on the 31st
and 30th with short months skipped, monthly interval 2 with consecutive
impossible months skipped, monthly 29th expansion across nonleap 2023 and the
2024/2028/2032 leap interval, the 2096/2104 leap-century skip, monthly
interval 3, and monthly expansion across the spring gap and fall fold. Against
the pinned build it printed
`libical matched 18 synthetic recurrence cases and 67 occurrences`.
Native tests assert the same UTC epoch instants and intended local wall times,
including a 2100 nonleap and 2000 leap boundary, monthly impossible-date skips,
monthly scan and year bounds, and rejected malformed rules, timezones and
monthly `BYDAY` rules.

The reference omits DTEND for instantaneous events. The daily interval and
monthly interval cases use the synthetic zone on both sides. Expansion rejects
a rule when consecutive generated UTC instants would repeat or run backwards,
including a full-day forward transition. The native bounded slice rejects
`BYDAY` with `FREQ=MONTHLY` as `UnsupportedRule`; pinned libical accepts monthly
`BYDAY` and ordinal prefixes. That is an explicit scope limitation, not a claim
of parity, and the reference fixture omits those rules rather than weakening
the compared cases.
