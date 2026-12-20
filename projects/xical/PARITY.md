# Parity and qualification

The initial denominator is RFC 5545 content lines and VCALENDAR/VEVENT with
parameters, TEXT escapes, UTC/date-only/floating values and finite recurrence;
named zones and tzdata are required in I2. Nothing here qualifies I0 or I1.

| Requirement | Status and evidence |
| --- | --- |
| CRLF unfolding and 75-octet UTF-8 folding | Native tests cover a continuation, a multibyte boundary and bare newline rejection. UTF-8 folding comparison remains open. |
| Parameter-free content name/value | Native test uses SUMMARY from RFC 5545 section 3.6.1; raw values retain colons and escapes. Names accept ASCII letters, digits and hyphens. |
| Parameters and escaped TEXT semantics | Parameters explicitly rejected; escape sequences remain raw and are not validated. |
| VCALENDAR/VEVENT structure, dates and recurrence | Not implemented. |
| libical differential and timezone fixtures | Two parameter-free properties matched pinned libical. No tzdata baseline selected. |
| Bounded resources and performance | Input capped at 1 MiB; no measured CPU, memory, scaling or independent baseline. |

`xsht api module:time` exposes clock and calendar conversion, and
`time.to_calendar` offers host-local or UTC conversion. Named-zone resolution,
civil arithmetic, streaming behavior and Unicode boundaries beyond the tested
folding case have not been compiler-probed. No XSH producer defect is claimed.

The pinned libical C library parsed and reserialized the same SUMMARY and
escaped DESCRIPTION as tests/content.xsh byte for byte. Configure the source
archive using CMake and Ninja with LIBICAL_GOBJECT_INTROSPECTION and
LIBICAL_GLIB disabled, then build target ical. With ref set to the absolute
build directory under the source tree, run in the lane

```sh
cc -I"$ref/src/libical" -I"$ref/../src/libical" reference/check.c -L"$ref/lib" -Wl,-rpath,"$ref/lib" -lical -o "$TMPDIR/check-ical"
"$TMPDIR/check-ical"
```
