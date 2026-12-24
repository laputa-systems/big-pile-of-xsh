##! JSON text as a tree that keeps every number as it was written.
##! json.decode refuses integers above 63 bits, which uint64 fields hold, and
##! does not tell one spelling of a number from another. This reader follows
##! RFC 8259 strictly and refuses an object with two members of one name.

use json

## Where the text stops being JSON, as a byte offset, or that it nests too deep.
export error SyntaxError = Unexpected(offset: Int) | DuplicateName(name: Str, offset: Int) | TooDeep

## One value. A number has the characters that stand in the text.
export enum Node {
    Nothing,
    Flag(Bool),
    Number(Str),
    Text(Str),
    Items(List[Node]),
    Object(List[Member]),
}

## One member of an object, in the order of the text.
export type Member = {name: Str, value: Node}

type Step = {node: Node, next: Int}

type Token = {text: Str, next: Int}

const NUMBER = rx"\A-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?\z"
const CONTROL = rx"[\x00-\x1f]"

# Characters that matter here, as bytes.
const QUOTE = 34
const COMMA = 44
const COLON = 58
const OPEN_LIST = 91
const CLOSE_LIST = 93
const OPEN_OBJECT = 123
const CLOSE_OBJECT = 125
const BACKSLASH = 92
const SPACES = [32, 9, 10, 13]

# + - . E e
const SIGNS = [43, 45, 46, 69, 101]

## Whether `text` is one JSON number and nothing else.
export pure is_number(text: Str) -> Bool {
  NUMBER.matches(text)
}

# The first byte at or after `start` that is not white space, or zero at the end.
pure skip_space(text: Str, start: Int) -> Int {
  var offset = start
  while (text.byte_at(offset) ?? 0) in SPACES { offset += 1 }
  offset
}

pure read_word(text: Str, start: Int, word: Str, node: Node) -> Result[Step, SyntaxError] {
  let next = start + word.byte_len()
  let is_word = next <= text.byte_len() and text.find(word, start:) == start
  if is_word { Ok(Step(node:, next:)) } else { Err(.Unexpected(offset: start)) }
}

pure is_number_byte(byte: Int) -> Bool {
  (byte >= 48 and byte <= 57) or byte in SIGNS
}

pure read_number(text: Str, start: Int) -> Result[Step, SyntaxError] {
  var next = start
  while is_number_byte(text.byte_at(next) ?? 0) { next += 1 }
  let digits = text.byte_slice(start, next - start)
  if is_number(digits) { Ok(Step(node: Number(digits), next:)) } else { Err(.Unexpected(offset: start)) }
}

# A string from its opening quote on.
pure read_string(text: Str, start: Int) -> Result[Token, SyntaxError] {
  var from = start + 1
  var has_escape = false
  loop {
    guard let end = text.find("\"", start: from) else { fail .Unexpected(offset: start) }
    var slashes = 0
    while end - slashes > from and text.byte_at(end - slashes - 1) == BACKSLASH { slashes += 1 }
    has_escape = has_escape or text.byte_slice(from, end - from).find("\\") != null
    from = end + 1
    break when slashes % 2 == 0
  }

  let body = text.byte_slice(start + 1, from - start - 2)
  if has_escape {
    if let Ok(value) = json.decode(text.byte_slice(start, from - start)) {
      if let Ok(plain) = value.require(Str) { return Ok(Token(plain, from)) }
    }

    fail .Unexpected(offset: start)
  }

  fail .Unexpected(offset: start) when CONTROL.matches(body)
  Ok(Token(body, from))
}

pure read_list(text: Str, start: Int, depth: Int) -> Result[Step, SyntaxError] {
  var offset = skip_space(text, start + 1)
  return Ok(Step(Items([]), offset + 1)) when text.byte_at(offset) == CLOSE_LIST

  let items: List[Node] = collect {
    loop {
      let item = read_value(text, offset, depth - 1)?
      yield item.node
      offset = skip_space(text, item.next)
      break when text.byte_at(offset) == CLOSE_LIST

      fail .Unexpected(offset:) when text.byte_at(offset) != COMMA
      offset += 1
    }
  }

  Ok(Step(Items(items), offset + 1))
}

pure read_object(text: Str, start: Int, depth: Int) -> Result[Step, SyntaxError] {
  var offset = skip_space(text, start + 1)
  return Ok(Step(Object([]), offset + 1)) when text.byte_at(offset) == CLOSE_OBJECT

  var names: Set[Str] = set.empty()
  let members: List[Member] = collect {
    loop {
      offset = skip_space(text, offset)
      fail .Unexpected(offset:) when text.byte_at(offset) != QUOTE
      let name = read_string(text, offset)?
      fail .DuplicateName(name: name.text, offset:) when name.text in names
      names = names.add(name.text)
      offset = skip_space(text, name.next)
      fail .Unexpected(offset:) when text.byte_at(offset) != COLON
      let item = read_value(text, offset + 1, depth - 1)?
      yield Member(name.text, item.node)
      offset = skip_space(text, item.next)
      break when text.byte_at(offset) == CLOSE_OBJECT

      fail .Unexpected(offset:) when text.byte_at(offset) != COMMA
      offset += 1
    }
  }

  Ok(Step(Object(members), offset + 1))
}

pure read_value(text: Str, start: Int, depth: Int) -> Result[Step, SyntaxError] {
  let offset = skip_space(text, start)
  let first = text.byte_at(offset) ?? 0
  if first == QUOTE {
    let found = read_string(text, offset)?
    return Ok(Step(Text(found.text), found.next))
  }

  if first == OPEN_LIST or first == OPEN_OBJECT {
    fail .TooDeep() when depth < 1
    return read_list(text, offset, depth) when first == OPEN_LIST
    return read_object(text, offset, depth)
  }

  # The first letters of false, null and true.
  match first {
    102 => read_word(text, offset, "false", Flag(false))
    110 => read_word(text, offset, "null", Nothing)
    116 => read_word(text, offset, "true", Flag(true))
    else => read_number(text, offset)
  }
}

## Read one document with at most `max_depth` lists and objects inside each other.
export pure parse(text: Str, max_depth = 100) -> Result[Node, SyntaxError] {
  let found = read_value(text, 0, max_depth)?
  let end = skip_space(text, found.next)
  if end == text.byte_len() { Ok(found.node) } else { Err(.Unexpected(offset: end)) }
}
