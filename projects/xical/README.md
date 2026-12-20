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

Explicit limits: these functions operate on already decoded UTF-8 strings, not
arbitrary byte streams; input is capped at 1 MiB and bare line breaks are
rejected. Parameter backslash and RFC 6868 caret encoding is neither decoded nor
serialized, and parameter serialization is not implemented. `decode_text`
decodes only the RFC 5545 escapes `\\`, `\,`, `\;`, `\n`, and `\N`; other
backslash sequences are rejected, and other characters are preserved without
value-type validation. Calendar/component validation, property value typing,
temporal values, timezone handling and recurrence are not implemented.

From this directory, with the root's admitted tools on PATH:

```sh
export XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off
xsht check .
xsht lint .
xsht fmt --check .
xsh ../../dev/test.xsh
```

The RFC example in the tests checks a VEVENT property, not a calendar parser.
See `PARITY.md` for the remaining qualification gates.
