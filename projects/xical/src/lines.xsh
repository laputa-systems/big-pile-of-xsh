##! RFC 5545 content-line framing for bounded UTF-8 text.

## Framing input was invalid or exceeded the size limit.
export enum LineError { InvalidLine, UnsupportedParameters, TooLarge }

## Maximum octets in one input or line: 1 MiB.
export const MAX_OCTETS = 1048576

## Split CRLF-terminated octets into unfolded logical lines without their CRLF.
## Folds are removed before UTF-8 decoding, so a fold may split a character.
export pure logical_lines(input: Bytes) -> Result[List[Str], LineError] {
  return Err(TooLarge) when input.len() > MAX_OCTETS
  return Err(InvalidLine) unless input.ends_with(b"\r\n")
  let physical = input.split(b"\r\n")
  let last = physical.len() - 1
  var index = 0
  Ok(
    collect {
      while index < last {
        let first = index
        index += 1
        while index < last and (physical[index].byte_at(0) ?? 0) in [32, 9] {
          index += 1
        }
    
        let octets = if index == first + 1 {
          physical[first]
        } else {
          bytes.concat([physical[first], @[part.slice(1) for part in physical[first + 1..index]]])
        }
    
        guard let line = octets.utf8() else {
          return Err(InvalidLine)
        }
    
        return Err(InvalidLine) when line.find("\r") != null or line.find("\n") != null
        yield line
      }
    },
  )
}

## Remove folding sequences from CRLF-terminated text.
export pure unfold(input: Str) -> Result[Str, LineError] {
  let logical = logical_lines(bytes.from_text(input))?
  Ok(logical.join("\r\n") + "\r\n")
}

## Fold one line at UTF-8 boundaries to at most 75 octets per line.
export pure fold(line: Str) -> Result[Str, LineError] {
  return Err(TooLarge) when line.byte_len() > MAX_OCTETS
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
