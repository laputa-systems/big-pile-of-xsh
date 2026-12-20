##! Parameter-free iCalendar content lines.

use lines

## A property name and its uninterpreted wire value.
export type ContentLine = {name: Str, value: Str}

pure valid_name(name: Str) -> Bool {
  return false when name.is_empty()

  var i = 0
  while i < name.byte_len() {
    let b = name.byte_at(i) ?? 0
    if ! ((b >= 65 and b <= 90) or (b >= 97 and b <= 122) or (b >= 48 and b <= 57) or b == 45) {
      return false
    }

    i += 1
  }

  true
}

## Parse an unfolded content line without its trailing CRLF.
export pure parse(input: Str) -> Result[ContentLine, lines.LineError] {
  fail .TooLarge when input.byte_len() > 1048576
  fail .InvalidLine when input.find("\r") != null or input.find("\n") != null
  let colon = input.find(":") ?? -1
  fail .InvalidLine when colon < 0
  let name = input.byte_slice(0, colon)
  fail .UnsupportedParameters when name.find(";") != null
  fail .InvalidLine unless valid_name(name)
  Ok({name: name, value: input.byte_slice(colon + 1)})
}

## Serialize one parameter-free content line with RFC 5545 folding.
export pure serialize(line: ContentLine) -> Result[Str, lines.LineError] {
  fail .InvalidLine unless valid_name(line.name)
  let value = line.name + ":" + line.value
  lines.fold(value)
}
