##! iCalendar content lines with bounded parameters and TEXT escapes.

use lines

const NAME_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-"

# Every ASCII control character except tab.
const CONTROLS = "\0\u{1}\u{2}\u{3}\u{4}\u{5}\u{6}\u{7}\u{8}\n\u{b}\u{c}\r\u{e}\u{f}\u{10}\u{11}\u{12}\u{13}\u{14}\u{15}\u{16}\u{17}\u{18}\u{19}\u{1a}\u{1b}\u{1c}\u{1d}\u{1e}\u{1f}\u{7f}"

## A property name and its uninterpreted wire value.
export type ContentLine = {name: Str, value: Str}

## A parsed parameter with unquoted values in wire order.
export type Parameter = {name: Str, values: List[Str]}

## A content line with parsed parameters and its uninterpreted wire value.
export type ParameterizedLine = {name: Str, parameters: List[Parameter], value: Str}

## Whether a name uses only ASCII letters, digits and hyphens.
export pure valid_name(name: Str) -> Bool {
  ! name.is_empty() and name.delete(NAME_CHARS).is_empty()
}

pure valid_safe_char(b: Int) -> Bool {
  return true when b == 9 or b == 32 or b == 33
  return true when b >= 128
  (b >= 35 and b <= 43) or (b >= 45 and b <= 57) or (b >= 60 and b <= 126)
}

pure valid_quoted_char(b: Int) -> Bool {
  return true when b == 9 or b == 32 or b == 33
  return true when b >= 128
  b >= 35 and b <= 126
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

## Parse a content line with bounded RFC 5545 parameters.
## Parameter values are unquoted and keep wire order; quoted delimiters do not
## terminate a parameter. The property value remains raw wire text. Malformed
## parameter syntax, bare line breaks and inputs over 1 MiB are rejected.
export pure parse_parameterized(input: Str) -> Result[ParameterizedLine, lines.LineError] {
  fail .TooLarge when input.byte_len() > 1048576
  fail .InvalidLine when input.find("\r") != null or input.find("\n") != null
  let length = input.byte_len()
  let colon = input.find(":") ?? length
  let semicolon = input.find(";") ?? length
  var index = if semicolon < colon { semicolon } else { colon }

  fail .InvalidLine when index >= length
  let name = input.byte_slice(0, index)
  fail .InvalidLine unless valid_name(name)
  var parameters: List[Parameter] = []
  while index < length and (input.byte_at(index) ?? 0) == 59 {
    index += 1
    let param_start = index
    while index < length {
      let b = input.byte_at(index) ?? 0
      break when b == 61 or b == 59 or b == 58
      index += 1
    }

    fail .InvalidLine when index >= length or (input.byte_at(index) ?? 0) != 61
    let param_name = input.byte_slice(param_start, index - param_start)
    fail .InvalidLine unless valid_name(param_name)
    index += 1
    var has_more_values = true
    let values: List[Str] = collect {
      while has_more_values {
        fail .InvalidLine when index >= length
        if (input.byte_at(index) ?? 0) == 34 {
          index += 1
          let value_start = index
          var closed = false
          while index < length {
            let b = input.byte_at(index) ?? 0
            if b == 34 {
              closed = true
              break
            }

            fail .InvalidLine unless valid_quoted_char(b)
            index += 1
          }

          fail .InvalidLine unless closed
          yield input.byte_slice(value_start, index - value_start)
          index += 1
          fail .InvalidLine when index >= length
          let delimiter = input.byte_at(index) ?? 0
          fail .InvalidLine when delimiter != 44 and delimiter != 59 and delimiter != 58
        } else {
          let value_start = index
          while index < length {
            let b = input.byte_at(index) ?? 0
            break when b == 44 or b == 59 or b == 58
            fail .InvalidLine unless valid_safe_char(b)
            index += 1
          }

          fail .InvalidLine when index >= length
          yield input.byte_slice(value_start, index - value_start)
        }

        let separator = input.byte_at(index) ?? 0
        if separator == 44 {
          index += 1
        } else {
          has_more_values = false
        }
      }
    }
    parameters += [{name: param_name, values: values}]
  }

  fail .InvalidLine when index >= length or (input.byte_at(index) ?? 0) != 58
  Ok({name: name, parameters: parameters, value: input.byte_slice(index + 1)})
}

## Decode RFC 5545 TEXT escapes.
## The escapes `\\`, `\,`, `\;` and `\n`/`\N` are decoded; any other escape,
## bare line breaks and inputs over 1 MiB are rejected. Other characters are
## preserved verbatim.
export pure decode_text(raw: Str) -> Result[Str, lines.LineError] {
  fail .TooLarge when raw.byte_len() > 1048576
  fail .InvalidLine when raw.find("\r") != null or raw.find("\n") != null
  let length = raw.byte_len()
  var segment = 0
  var index = 0
  let parts: List[Str] = collect {
    while index < length {
      if (raw.byte_at(index) ?? 0) == 92 {
        yield raw.byte_slice(segment, index - segment)
        fail .InvalidLine when index + 1 >= length
        let escaped = raw.byte_at(index + 1) ?? 0
        if escaped == 92 {
          yield "\\"
        } else if escaped == 44 {
          yield ","
        } else if escaped == 59 {
          yield ";"
        } else if escaped == 110 or escaped == 78 {
          yield "\n"
        } else {
          fail .InvalidLine
        }

        index += 2
        segment = index
      } else {
        index += 1
      }
    }

    yield raw.byte_slice(segment, length - segment)
  }
  Ok(parts.join(""))
}

## Serialize one parameter-free content line with RFC 5545 folding.
export pure serialize(line: ContentLine) -> Result[Str, lines.LineError] {
  fail .InvalidLine unless valid_name(line.name)
  let value = line.name + ":" + line.value
  lines.fold(value)
}

## Encode plain text as an RFC 5545 TEXT value; `decode_text` is the inverse.
## Line feeds become `\n`. Other control characters except tab are rejected.
export pure encode_text(text: Str) -> Result[Str, lines.LineError] {
  fail .TooLarge when text.byte_len() > 1048576
  let escaped = text.replace("\\", with: "\\\\")
    .replace(";", with: "\\;")
    .replace(",", with: "\\,")
    .replace("\n", with: "\\n")
  fail .InvalidLine unless valid_value(escaped)
  Ok(escaped)
}

## Whether raw value text is free of the control characters RFC 5545 excludes.
export pure valid_value(value: Str) -> Bool {
  value.delete(CONTROLS).byte_len() == value.byte_len()
}

# RFC 5545 has no escape for a double quote inside a parameter value.
pure parameter_text(value: Str) -> Result[Str, lines.LineError] {
  fail .InvalidLine when "\"" in value
  fail .InvalidLine unless valid_value(value)
  return Ok("\"" + value + "\"") when value.is_empty() or ":" in value or ";" in value or "," in value
  Ok(value)
}

## Serialize a content line with its parameters and RFC 5545 folding.
## A parameter value is quoted when it is empty or holds `:`, `;` or `,`.
export pure serialize_parameterized(line: ParameterizedLine) -> Result[Str, lines.LineError] {
  fail .InvalidLine unless valid_name(line.name)
  fail .InvalidLine unless valid_value(line.value)
  let parameters: List[Str] = collect {
    for parameter in line.parameters {
      fail .InvalidLine unless valid_name(parameter.name)
      fail .InvalidLine when parameter.values.is_empty()
      let values = [parameter_text(value)? for value in parameter.values]
      yield ";" + parameter.name + "=" + values.join(",")
    }
  }
  lines.fold(line.name + parameters.join("") + ":" + line.value)
}

## Return the only value of a parameter, or null when it is absent.
## A repeated parameter or one with several values is rejected.
export pure single_parameter(line: ParameterizedLine, name: Str) -> Result[Str?, lines.LineError] {
  let found = [parameter.values for parameter in line.parameters if parameter.name.upper() == name]
  return Ok(null) when found.is_empty()
  fail .InvalidLine when found.len() > 1 or found[0].len() != 1
  Ok(found[0][0])
}
