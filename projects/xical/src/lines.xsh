##! RFC 5545 content-line framing for bounded UTF-8 text.

## Framing input was invalid or exceeded the size limit.
export enum LineError { InvalidLine, UnsupportedParameters, TooLarge }

## Remove folding sequences from CRLF-terminated text.
export pure unfold(input: Str) -> Result[Str, LineError] {
  return Err(TooLarge) when input.byte_len() > 1048576
  return Err(InvalidLine) unless input.ends_with("\r\n")
  let result = input.replace("\r\n ", with: "").replace("\r\n\t", with: "")
  let parts = result.split("\r\n")
  for part in parts {
    return Err(InvalidLine) when part.find("\r") != null or part.find("\n") != null
  }

  Ok(result)
}

## Fold one line at UTF-8 boundaries to at most 75 octets per line.
export pure fold(line: Str) -> Result[Str, LineError] {
  return Err(TooLarge) when line.byte_len() > 1048576
  return Err(InvalidLine) when line.find("\r") != null or line.find("\n") != null
  var output = ""
  var offset = 0
  var width = 75
  while line.byte_len() - offset > width {
    var end = offset + width
    while end > offset and (line.byte_at(end) ?? 0) >= 128 and (line.byte_at(end) ?? 0) < 192 {
      end -= 1
    }

    output = output + line.byte_slice(offset, end - offset) + "\r\n "
    offset = end
    width = 74
  }

  Ok(output + line.byte_slice(offset) + "\r\n")
}
