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

test parse_single_parameter {
  let expected: Result[content.ParameterizedLine, lines.LineError] = Ok(
    {name: "DTSTART", parameters: [{name: "VALUE", values: ["DATE"]}], value: "19970714"},
  )
  assert content.parse_parameterized("DTSTART;VALUE=DATE:19970714") == expected
  let plain: Result[content.ParameterizedLine, lines.LineError] = Ok(
    {name: "SUMMARY", parameters: [], value: "Bastille Day Party"},
  )
  assert content.parse_parameterized("SUMMARY:Bastille Day Party") == plain
}

test parse_quoted_parameter_delimiters {
  let input = "ATTENDEE;CN=\"Doe, John:Team;Lead\";ROLE=REQ-PARTICIPANT:mailto:jdoe@example.com"
  let expected: Result[content.ParameterizedLine, lines.LineError] = Ok({
    name: "ATTENDEE",
    parameters: [{name: "CN", values: ["Doe, John:Team;Lead"]}, {name: "ROLE", values: ["REQ-PARTICIPANT"]}],
    value: "mailto:jdoe@example.com",
  })
  assert content.parse_parameterized(input) == expected
  let alt: Result[content.ParameterizedLine, lines.LineError] = Ok(
    {name: "DESCRIPTION", parameters: [{name: "ALTREP", values: ["cid:part1@example.org"]}], value: "The meeting"},
  )
  assert content.parse_parameterized("DESCRIPTION;ALTREP=\"cid:part1@example.org\":The meeting") == alt
}

test parse_multivalued_and_empty_parameters {
  let multi = "ATTENDEE;MEMBER=\"mailto:a@x\",\"mailto:b@x\":mailto:c@x"
  let expected: Result[content.ParameterizedLine, lines.LineError] = Ok(
    {name: "ATTENDEE", parameters: [{name: "MEMBER", values: ["mailto:a@x", "mailto:b@x"]}], value: "mailto:c@x"},
  )
  assert content.parse_parameterized(multi) == expected
  let empty = "ATTENDEE;CN=\"\":mailto:a@example.com"
  let empty_expected: Result[content.ParameterizedLine, lines.LineError] = Ok(
    {name: "ATTENDEE", parameters: [{name: "CN", values: [""]}], value: "mailto:a@example.com"},
  )
  assert content.parse_parameterized(empty) == empty_expected
  let spaced = "ATTENDEE;CN=John Doe:mailto:jdoe@example.com"
  let spaced_expected: Result[content.ParameterizedLine, lines.LineError] = Ok(
    {name: "ATTENDEE", parameters: [{name: "CN", values: ["John Doe"]}], value: "mailto:jdoe@example.com"},
  )
  assert content.parse_parameterized(spaced) == spaced_expected
}

test reject_malformed_parameters {
  let malformed = [
    "DTSTART;VALUE=DATE",
    "DTSTART;VALUE:19970714",
    "DTSTART;=DATE:19970714",
    "DTSTART;VALUE=DATE;:19970714",
    "ATTENDEE;CN=\"unterminated:mailto:a@example.com",
    "ATTENDEE;CN=\"A\"B:mailto:a@example.com",
    "ATTENDEE;CN=A\"B:mailto:a@example.com",
    "ATTENDEE;CN=A;B:mailto:a@example.com",
    "BAD NAME;CN=a:value",
    "SUMMARY;BAD NAME=a:value",
    "ATTENDEE;CN=\"A\nB\":mailto:a@example.com",
  ]
  for input in malformed {
    assert content.parse_parameterized(input) == Err(lines.InvalidLine)
  }
}

test decode_text_escapes {
  let raw = "Line 1\\nLine 2\\, please\\; end\\\\"
  let expected: Result[Str, lines.LineError] = Ok("Line 1\nLine 2, please; end\\")
  assert content.decode_text(raw) == expected
  let comma: Result[Str, lines.LineError] = Ok("Meet at 12:30, please")
  assert content.decode_text("Meet at 12:30\\, please") == comma
  let upper: Result[Str, lines.LineError] = Ok("one\ntwo")
  assert content.decode_text("one\\Ntwo") == upper
  let unicode: Result[Str, lines.LineError] = Ok("café, naïve")
  assert content.decode_text("café\\, naïve") == unicode
}

test reject_malformed_text_escapes {
  let malformed = ["trailing\\", "bad\\qescape", "bad\\t", "a\nb"]
  for input in malformed {
    assert content.decode_text(input) == Err(lines.InvalidLine)
  }
}

test reject_oversized_and_preserve_raw_api {
  var big = "a"
  while big.byte_len() <= 1048576 {
    big = big + big
  }

  assert content.parse_parameterized(big) == Err(lines.TooLarge)
  assert content.decode_text(big) == Err(lines.TooLarge)
  assert content.parse("ATTENDEE;CN=\"Doe, John\":mailto:jdoe@example.com") == Err(lines.UnsupportedParameters)
  let raw = "Meet at 12:30\\, please"
  let expected: Result[content.ContentLine, lines.LineError] = Ok({name: "DESCRIPTION", value: raw})
  assert content.parse("DESCRIPTION:" + raw) == expected
}

test name_and_value_characters_match_the_grammar {
  for code in range(128) {
    let character = bytes.from_ints([code])?.utf8()?
    let letter = (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
    assert content.valid_name(character) == (letter or (code >= 48 and code <= 57) or code == 45)
    assert content.valid_value(character) == (code == 9 or (code >= 32 and code != 127))
  }

  assert ! content.valid_name("")
  assert content.valid_value("")
  assert ! content.valid_name("é")
  assert content.valid_value("é")
}

test parameters_are_written_with_the_quotes_they_need {
  let line = content.ParameterizedLine(
    name: "ATTENDEE",
    parameters: [{name: "CN", values: ["Doe, Jane"]}, {name: "MEMBER", values: ["a:b", "plain", ""]}],
    value: "mailto:jane@xical.invalid",
  )
  let expected = "ATTENDEE;CN=\"Doe, Jane\";MEMBER=\"a:b\",plain,\"\":mailto:jane@xical.invalid\r\n"
  assert (content.serialize_parameterized(line) ?? "") == expected
}
