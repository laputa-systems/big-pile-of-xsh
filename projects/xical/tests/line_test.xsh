use lines

test unfold_rfc_example {
  let value: Result[Str, lines.LineError] = Ok("DESCRIPTION:This is a long description that exists on a long line.\r\n")
  assert lines.unfold("DESCRIPTION:This is a long description\r\n  that exists on a long line.\r\n") == value
}

test fold_utf8_on_boundary {
  let input = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaé"
  let prefix = input.byte_slice(0, 74)
  let folded: Result[Str, lines.LineError] = Ok(prefix + "\r\n é\r\n")
  let unfolded: Result[Str, lines.LineError] = Ok(input + "\r\n")
  assert lines.fold(input) == folded
  assert lines.unfold("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\r\n é\r\n") == unfolded
}

test reject_bare_newline {
  assert lines.fold("SUMMARY:a\nb") == Err(lines.InvalidLine)
  assert lines.unfold("SUMMARY:a\nb\r\n") == Err(lines.InvalidLine)
}

test unfold_octets_before_decoding {
  let split: Result[List[Str], lines.LineError] = Ok(["SUMMARY:café", "X-A:b"])
  assert lines.logical_lines(b"SUMMARY:caf\xc3\r\n \xa9\r\nX-A:\r\n\tb\r\n") == split
  assert lines.logical_lines(b"SUMMARY:caf\xc3\r\n") == Err(lines.InvalidLine)
}

test unfold_does_not_join_across_an_empty_line {
  let kept: Result[List[Str], lines.LineError] = Ok(["A:1", "\tB:2"])
  assert lines.logical_lines(b"A:1\r\n\r\n \tB:2\r\n") == kept
}
