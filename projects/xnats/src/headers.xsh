##! Message header blocks: `NATS/1.0`, an optional status, then `Name: value`
##! lines and an empty line. The broker does not look inside them; clients do.

const VERSION = b"NATS/1.0"
const SPACES = [9, 10, 13, 32]

## One header. Names keep their case, and a name may come more than once.
export type Field = {name: Str, value: Str}

## A decoded block. `status` is empty unless the first line holds one.
export type Headers = {status: Str, description: Str, fields: List[Field]}

pure valid_name(name: Str) -> Bool {
  rx"\A[!-9;-~]+\z".matches(name)
}

# Spaces, tabs and line ends at both ends are not part of a value.
pure trimmed(value: Str) -> Str {
  var start = 0
  var end = value.byte_len()
  while start < end and (value.byte_at(start) ?? 0) in SPACES { start += 1 }
  while end > start and (value.byte_at(end - 1) ?? 0) in SPACES { end -= 1 }
  value.byte_slice(start, end - start)
}

# Ends each line at LF and takes one CR before it away.
pure split_lines(block: Bytes) -> List[Bytes] {
  var lines = []
  var rest = block
  loop {
    guard let at = rest.find(b"\n") else { return lines }
    lines += [rest[..if at > 0 and rest.byte_at(at - 1) == 13 { at - 1 } else { at }]]
    rest = rest[at + 1..]
  }
}

## Writes a header block, or nothing for no fields. As in nats.go, a name needs
## printable ASCII without a colon and line ends inside a value become spaces.
export pure encode(fields: List[Field]) -> Result[Bytes, Error] {
  return Ok(b"") when fields.is_empty()
  var lines = ["NATS/1.0"]
  for field in fields {
    fail f"bad header name {field.name}" unless valid_name(field.name)
    lines += [f"{field.name}: {trimmed(field.value).replace("\r", with: " ").replace("\n", with: " ")}"]
  }

  Ok(bytes.from_text(lines.join("\r\n") + "\r\n\r\n"))
}

## Reads a header block. What follows the empty line is ignored and a line
## without a name is passed over, as in nats.go. A block has to be UTF-8.
export pure decode(block: Bytes) -> Result[Headers, Error] {
  let lines = split_lines(block)
  fail "bad header block" when lines.is_empty() or lines[0].len() < VERSION.len() or lines[0][..VERSION.len()] != VERSION
  let after = lines[0][VERSION.len()..]
  var status = ""
  var description = ""
  if ! after.is_empty() {
    fail "bad header block" unless after.byte_at(0) == 32 or after.byte_at(0) == 9
    let words = bytes.from_text((after as Str).trim())
    fail "bad header block" when words.len() < 3
    status = words[..3] as Str
    description = (words[3..] as Str).trim()
  }

  var fields: List[Field] = []
  for line in lines[1..] {
    return Ok({status: status, description: description, fields: fields}) when line.is_empty()
    guard let colon = line.find(b":") else { fail "bad header block" }
    continue when colon == 0
    var start = colon + 1
    while line.byte_at(start) == 32 or line.byte_at(start) == 9 { start += 1 }
    fields += [Field(name: line[..colon] as Str, value: line[start..] as Str)]
  }

  fail "bad header block"
}

## The first value of a header, or null.
export pure first(headers: Headers, name: Str) -> Str? {
  for field in headers.fields {
    return field.value when field.name == name
  }

  null
}
