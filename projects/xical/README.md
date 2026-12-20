# xical

This native XSH slice handles bounded iCalendar content lines: unfold CRLF
continuations, parse a property name and raw wire value, parse RFC 5545
parameters additively (`parse_parameterized`) including quoted delimiters and
malformed syntax rejection, decode RFC 5545 TEXT escapes (`decode_text`), and
serialize a parameter-free property with UTF-8-aware 75-octet folding.

The original raw API is preserved: `parse` still returns
`UnsupportedParameters` for a parameterized line and leaves escape sequences
raw. `parse_parameterized` returns unquoted parameter values in wire order while
keeping the property value as raw wire text.

Additive temporal modules implement explicit-transition timezone resolution
(`timezone`) and bounded timezone-aware daily, weekly and monthly recurrence
expansion (`recurrence`). Timezones are explicit synthetic transition lists with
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

Explicit limits: the content functions operate on already decoded UTF-8
strings, not arbitrary byte streams; input is capped at 1 MiB and bare line
breaks are rejected. Parameter backslash and RFC 6868 caret encoding is neither
decoded nor serialized, and parameter serialization is not implemented.
`decode_text` decodes only the RFC 5545 escapes `\\`, `\,`, `\;`, `\n`, and
`\N`; other backslash sequences are rejected, and other characters are
preserved without value-type validation.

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
other frequencies, monthly `BYDAY` expansion, `WKST` values other than `MO`,
VTIMEZONE parsing, named zones and tzdata, `RDATE`/`EXDATE`, durations, the
all-day/DATE-only/floating distinction, and VEVENT/VCALENDAR validation are not
implemented.

From this directory, with the root's admitted tools on PATH:

```sh
export XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off
xsht check .
xsht lint .
xsht fmt --check .
xsh ../../dev/test.xsh
```

The RFC example in the tests checks a VEVENT property, not a calendar parser.
`reference/recurrence.c` is a dev-only synthetic VTIMEZONE recurrence case
checked against pinned libical. See `PARITY.md` for the remaining qualification
gates.
