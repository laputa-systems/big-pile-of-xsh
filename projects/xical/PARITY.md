# Parity and qualification

The initial denominator is RFC 5545 content lines and VCALENDAR/VEVENT with
parameters, TEXT escapes, UTC/date-only/floating values and finite recurrence;
named zones and tzdata are required in I2. Nothing here qualifies I0 or I1.

| Requirement | Status and evidence |
| --- | --- |
| CRLF unfolding and 75-octet UTF-8 folding | Native tests cover a continuation, a multibyte boundary and bare newline rejection. UTF-8 folding comparison remains open. |
| Parameter-free content name/value | Native test uses SUMMARY from RFC 5545 section 3.6.1; raw values retain colons and escapes. Names accept ASCII letters, digits and hyphens. |
| Bounded parameters and TEXT escapes | Additive `parse_parameterized` parses semicolon-separated parameters with comma-separated values, unquotes quoted values, treats quoted `;`, `:` and `,` as data, and rejects malformed syntax with `InvalidLine`. `decode_text` decodes RFC 5545 `\\`, `\,`, `\;`, `\n` and `\N` and rejects other escapes. The original raw `parse`/`serialize` API is unchanged. Limit: no parameter serialization, RFC 6868 caret decoding or value-type validation. |
| VCALENDAR/VEVENT structure, dates and recurrence | VCALENDAR/VEVENT export, temporal property parsing, RDATE/EXDATE, VTIMEZONE parsing, named zones and tzdata remain not implemented. Additive `timezone` and `recurrence` modules implement explicit-transition timezone resolution and bounded timezone-aware daily/weekly expansion: required COUNT, INTERVAL, BYDAY with WKST=MO, leap days, DST gaps (offset before the gap), DST folds (first occurrence) and explicit rejects for unsupported or unsynchronized rules. |
| libical differential and timezone fixtures | Pinned libical matched 11 serialized content-line cases, including quoted delimiters, multivalued and empty parameters and TEXT escapes, and rejected 5 malformed cases. It also matched 9 synthetic VTIMEZONE recurrence cases with 33 occurrences. No tzdata baseline selected. |
| Bounded resources and performance | Content inputs over 1 MiB are rejected by framing, parsing, parameter parsing and TEXT decoding. Recurrence rejects rule text over 1024 bytes, more than 64 timezone transitions, and COUNT or INTERVAL over 1024, and requires COUNT for a finite result. No measured CPU, memory, scaling or independent baseline. |

`xsht api module:time` exposes clock and calendar conversion, and
`time.to_calendar` offers host-local or UTC conversion. Named-zone resolution,
host timezone database use, streaming behavior and Unicode boundaries beyond
the tested folding case have not been compiler-probed. The `timezone` and
`recurrence` modules are pure functions over bounded Gregorian fields and
explicit transitions and do not use the `time` module or host zone data. No XSH
producer defect is claimed.

The pinned libical C library parsed and reserialized 11 content-line cases byte
for byte and rejected the 5 malformed cases exercised by `reference/check.c`.
The cases cover parameter-free properties, `VALUE=DATE`, quoted parameter
delimiters, multivalued and empty parameters, an unquoted parameter with a
space, and RFC 5545 TEXT escapes including UTF-8 text. Configure the source
archive using CMake and Ninja with LIBICAL_GOBJECT_INTROSPECTION,
LIBICAL_GLIB_BUILD_DOCS and LIBICAL_GLIB disabled, then build target ical. With ref set to the absolute
build directory under the source tree, run in the lane

```sh
cc -I"$ref/src/libical" -I"$ref/../src/libical" reference/check.c -L"$ref/lib" -Wl,-rpath,"$ref/lib" -lical -o "$TMPDIR/check-ical"
"$TMPDIR/check-ical"
cc -I"$ref/src/libical" -I"$ref/../src/libical" reference/recurrence.c -L"$ref/lib" -Wl,-rpath,"$ref/lib" -lical -o "$TMPDIR/recurrence-check"
"$TMPDIR/recurrence-check"
```

`reference/recurrence.c` is a dev-only synthetic fixture, not a production
import. Its `XICAL/Synthetic` VTIMEZONE declares explicit 2024-03-10 02:00
spring-forward (`-0500` to `-0400`) and 2024-11-03 02:00 fall-back (`-0400` to
`-0500`) transitions without using host tzdata. The nine cases cover daily
expansion across the spring gap and fall fold, weekly `INTERVAL`/`BYDAY`,
daily `BYDAY` filtering, 2024 leap day and 2023 nonleap February, weekly leap
Thursday, weekly plain interval and daily interval. Against the pinned build it
printed `libical matched 9 synthetic recurrence cases and 33 occurrences`.
Native tests assert the same UTC epoch instants and intended local wall times,
including a 2100 nonleap and 2000 leap boundary and rejected malformed rules,
timezones and bounds.

The reference omits DTEND for instantaneous events. The daily interval
case uses the synthetic zone on both sides. Expansion rejects a rule
when consecutive generated UTC instants would repeat or run backwards,
including a full-day forward transition.
