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
