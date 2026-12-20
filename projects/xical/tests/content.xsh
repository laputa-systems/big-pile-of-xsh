use content
use lines

test rfc_event_content {
  let input = "SUMMARY:Bastille Day Party"
  let expected: Result[content.ContentLine, lines.LineError] = Ok({name: "SUMMARY", value: "Bastille Day Party"})
  let output: Result[Str, lines.LineError] = Ok("SUMMARY:Bastille Day Party\r\n")
  assert content.parse(input) == expected
  assert content.serialize({name: "SUMMARY", value: "Bastille Day Party"}) == output
}

test preserve_value_and_reject_parameters {
  let text = "Meet at 12:30\\, please"
  let expected: Result[content.ContentLine, lines.LineError] = Ok({name: "DESCRIPTION", value: text})
  let serialized: Result[Str, lines.LineError] = Ok("DESCRIPTION:" + text + "\r\n")
  assert content.serialize({name: "DESCRIPTION", value: text}) == serialized
  assert content.parse("DESCRIPTION:Meet at 12:30\\, please") == expected
  assert content.parse("DTSTART;VALUE=DATE:19970714") == Err(lines.UnsupportedParameters)
  assert content.parse("BAD NAME:value") == Err(lines.InvalidLine)
  assert content.parse("SUMMARY") == Err(lines.InvalidLine)
  assert content.serialize({name: "SUMMARY", value: "a\nb"}) == Err(lines.InvalidLine)
}
