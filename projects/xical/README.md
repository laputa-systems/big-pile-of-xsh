# xical

This first native XSH slice handles parameter-free iCalendar content lines:
unfold CRLF continuations, parse a property name and raw wire value, and
serialize a property with UTF-8-aware 75-octet folding. Values are preserved
as wire text; escape decoding, parameters, calendar/component validation,
temporal values and recurrence are not implemented. Parsing a parameterized
line returns `UnsupportedParameters`. Framing and parsing reject bare line
breaks and inputs over 1 MiB; these functions operate on already decoded UTF-8
strings, not arbitrary byte streams.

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
