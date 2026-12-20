# Parity and qualification

The initial denominator is RFC 5545 content lines and VCALENDAR/VEVENT with
parameters, TEXT escapes, UTC/date-only/floating values and finite recurrence;
named zones and tzdata are required in I2. Nothing here qualifies I0 or I1.

| Requirement | Status and evidence |
| --- | --- |
| CRLF unfolding and 75-octet UTF-8 folding | Native tests cover a continuation, a multibyte boundary and bare newline rejection. UTF-8 folding comparison remains open. |
| Parameter-free content name/value | Native test uses SUMMARY from RFC 5545 section 3.6.1; raw values retain colons and escapes. Names accept ASCII letters, digits and hyphens. |
| Bounded parameters and TEXT escapes | Additive `parse_parameterized` parses semicolon-separated parameters with comma-separated values, unquotes quoted values, treats quoted `;`, `:` and `,` as data, and rejects malformed syntax with `InvalidLine`. `decode_text` decodes RFC 5545 `\\`, `\,`, `\;`, `\n` and `\N` and rejects other escapes. The original raw `parse`/`serialize` API is unchanged. Limit: no parameter serialization, RFC 6868 caret decoding or value-type validation. |
| VCALENDAR/VEVENT structure, dates and recurrence | Not implemented. |
| libical differential and timezone fixtures | Pinned libical matched 11 serialized content-line cases, including quoted delimiters, multivalued and empty parameters and TEXT escapes, and rejected 5 malformed cases. No tzdata baseline selected. |
| Bounded resources and performance | Inputs over 1 MiB are rejected by framing, parsing, parameter parsing and TEXT decoding; no measured CPU, memory, scaling or independent baseline. |

`xsht api module:time` exposes clock and calendar conversion, and
`time.to_calendar` offers host-local or UTC conversion. Named-zone resolution,
civil arithmetic, streaming behavior and Unicode boundaries beyond the tested
folding case have not been compiler-probed. No XSH producer defect is claimed.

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
```
