##! The bytes of an Automerge change: LEB128 numbers, run-length encoded
##! columns, and the frame of dependencies, author, counters and columns around
##! them. Every reader refuses a form that Automerge would not write itself.

const MAX_COLUMNS = 32
const MAX_DEPENDENCIES = 1024
const MAX_ACTORS = 256
const MAX_ACTOR_BYTES = 128
const MAX_MESSAGE_BYTES = 16777216
const MAX_KEY_BYTES = 4096

## The highest operation counter Automerge 3.6.0 accepts in a change.
export const MAX_COUNTER = 4294967294

const HEX = rx"\A(?:[0-9a-f]{2})+\z"

## The column of object actors.
export const COL_OBJ_ACTOR = 1

## The column of object counters.
export const COL_OBJ_COUNTER = 2

## The column of element actors.
export const COL_KEY_ACTOR = 17

## The column of element counters.
export const COL_KEY_COUNTER = 19

## The column of map keys.
export const COL_KEY_STRING = 21

## The column of insert flags.
export const COL_INSERT = 52

## The column of actions.
export const COL_ACTION = 66

## The column of value types and lengths.
export const COL_VALUE_META = 86

## The column of value bytes.
export const COL_VALUE = 87

## The column of predecessor counts.
export const COL_PRED_COUNT = 112

## The column of predecessor actors.
export const COL_PRED_ACTOR = 113

## The column of predecessor counters.
export const COL_PRED_COUNTER = 115

## The column of mark expansion.
export const COL_EXPAND = 148

## The column of mark names.
export const COL_MARK_NAME = 165

## A number and the offset after it.
export type IntRead = {value: Int, next: Int}

## Bytes and the offset after them.
export type BytesRead = {value: Bytes, next: Int}

## Text and the offset after it.
export type TextRead = {value: Str, next: Int}

## A column number and its length.
export type SpecLen = {spec: Int, length: Int}

## One column of a change.
export type Column = {spec: Int, data: Bytes}

pure pow2(n: Int) -> Int {
  var result = 1
  var i = 0
  while i < n {
    result = result * 2
    i = i + 1
  }

  result
}

## Add, or report an overflow.
export pure add_checked(a: Int, b: Int) -> Result[Int, Error] {
  return Err(error.failure("integer overflow")) when b > 0 and a > 9223372036854775807 - b
  return Err(error.failure("integer overflow")) when b < 0 and a < -9223372036854775807 - 1 - b
  Ok(a + b)
}

pure read_byte(data: Bytes, pos: Int) -> Result[Int, Error] {
  let value = data.byte_at(pos)
  if value == null {
    Err(error.failure("truncated change"))
  } else {
    Ok(value)
  }
}

## Read an unsigned number.
export pure read_uleb(data: Bytes, pos: Int) -> Result[IntRead, Error] {
  var result = 0
  var shift = 0
  var i = pos
  loop {
    let b = read_byte(data, i)?
    i = i + 1
    let payload = b.bit_and(127)
    let next_shift = shift + 7
    if b.bit_and(128) == 0 {
      return Err(error.failure("leb128 overflow")) when next_shift > 64 and payload > 1
      return Err(error.failure("leb128 overlong")) when next_shift > 7 and payload == 0
      if shift <= 56 {
        result = result + payload * pow2(shift)
      } else if shift == 63 {
        return Err(error.failure("leb128 overflow")) when payload != 0
      } else {
        return Err(error.failure("leb128 overflow"))
      }

      return Ok({value: result, next: i})
    }

    return Err(error.failure("leb128 overflow")) when next_shift > 64
    if shift <= 56 {
      result = result + payload * pow2(shift)
    } else if shift == 63 {
      return Err(error.failure("leb128 overflow")) when payload != 0
    } else {
      return Err(error.failure("leb128 overflow"))
    }

    shift = next_shift
  }
}

## Read a signed number.
export pure read_sleb(data: Bytes, pos: Int) -> Result[IntRead, Error] {
  var result = 0
  var shift = 0
  var i = pos
  var prev = 0
  loop {
    let b = read_byte(data, i)?
    i = i + 1
    let payload = b.bit_and(127)
    let next_shift = shift + 7
    if b.bit_and(128) != 0 {
      return Err(error.failure("leb128 overflow")) when next_shift > 64
      if shift <= 56 {
        result = result + payload * pow2(shift)
      } else if shift == 63 {
        return Err(error.failure("leb128 overflow")) when payload != 0
      } else {
        return Err(error.failure("leb128 overflow"))
      }

      prev = b
      shift = next_shift
    } else {
      return Err(error.failure("leb128 overflow")) when next_shift > 64 and payload != 0 and payload != 127
      let overlong = next_shift > 7
        and ((payload == 0 and prev.bit_and(64) == 0) or (payload == 127 and prev.bit_and(64) != 0))
      return Err(error.failure("leb128 overlong")) when overlong
      if shift <= 56 {
        result = result + payload * pow2(shift)
      } else if shift == 63 {
        if payload == 127 {
          result = result + (-9223372036854775807 - 1)
        } else if payload != 0 {
          return Err(error.failure("leb128 overflow"))
        }
      } else {
        return Err(error.failure("leb128 overflow"))
      }

      if next_shift <= 63 and payload.bit_and(64) != 0 {
        if next_shift == 63 {
          result = result + (-9223372036854775807 - 1)
        } else {
          result = result - pow2(next_shift)
        }
      }

      return Ok({value: result, next: i})
    }
  }
}

pure read_length_bytes(data: Bytes, pos: Int, max_length: Int) -> Result[BytesRead, Error] {
  let length = read_uleb(data, pos)?
  return Err(error.failure("length limit exceeded")) when length.value > max_length
  return Err(error.failure("truncated change")) when length.next > data.len() or length.value > data.len() - length.next
  Ok({value: data.slice(length.next, length.value), next: length.next + length.value})
}

pure read_string(data: Bytes, pos: Int, max_bytes: Int) -> Result[TextRead, Error] {
  let length = read_uleb(data, pos)?
  return Err(error.failure("string limit exceeded")) when length.value > max_bytes
  return Err(error.failure("truncated change")) when length.next > data.len() or length.value > data.len() - length.next
  let raw = data.slice(length.next, length.value)
  if let Ok(text) = raw.utf8() {
    Ok({value: text, next: length.next + length.value})
  } else {
    Err(error.failure("invalid UTF-8 string"))
  }
}

## Return the bytes of a column.
export pure find_column(columns: List[Column], spec: Int) -> Bytes? {
  for column in columns {
    return column.data when column.spec == spec
  }

  null
}

pure known_column(spec: Int) -> Bool {
  spec == COL_OBJ_ACTOR
    or spec == COL_OBJ_COUNTER
    or spec == COL_KEY_ACTOR
    or spec == COL_KEY_COUNTER
    or spec == COL_KEY_STRING
    or spec == COL_INSERT
    or spec == COL_ACTION
    or spec == COL_VALUE_META
    or spec == COL_VALUE
    or spec == COL_PRED_COUNT
    or spec == COL_PRED_ACTOR
    or spec == COL_PRED_COUNTER
}

pure null_ints(count: Int) -> List[Int?] {
  let out: List[Int?] = collect {
    var i = 0
    while i < count {
      yield null
      i = i + 1
    }
  }
  out
}

pure null_strings(count: Int) -> List[Str?] {
  let out: List[Str?] = collect {
    var i = 0
    while i < count {
      yield null
      i = i + 1
    }
  }
  out
}

pure decode_rle_uint(data: Bytes, max_values: Int) -> Result[List[Int?], Error] {
  var out: List[Int?] = []
  var pos = 0
  while pos < data.len() {
    let count = read_sleb(data, pos)?
    pos = count.next
    if count.value > 0 {
      let room = max_values - out.len()
      return Err(error.failure("column limit exceeded")) when count.value > room
      let item = read_uleb(data, pos)?
      pos = item.next
      var j = 0
      while j < count.value {
        out += [item.value]
        j = j + 1
      }
    } else if count.value < 0 {
      let room = max_values - out.len()
      return Err(error.failure("column limit exceeded")) when count.value < -room
      let total = -count.value
      var j = 0
      while j < total {
        let item = read_uleb(data, pos)?
        pos = item.next
        out += [item.value]
        j = j + 1
      }
    } else {
      let run_value = read_uleb(data, pos)?
      pos = run_value.next
      let room = max_values - out.len()
      return Err(error.failure("column limit exceeded")) when run_value.value > room
      var j = 0
      while j < run_value.value {
        out += [null]
        j = j + 1
      }
    }
  }

  Ok(out)
}

pure decode_rle_signed(data: Bytes, max_values: Int) -> Result[List[Int?], Error] {
  var out: List[Int?] = []
  var pos = 0
  while pos < data.len() {
    let count = read_sleb(data, pos)?
    pos = count.next
    if count.value > 0 {
      let room = max_values - out.len()
      return Err(error.failure("column limit exceeded")) when count.value > room
      let item = read_sleb(data, pos)?
      pos = item.next
      var j = 0
      while j < count.value {
        out += [item.value]
        j = j + 1
      }
    } else if count.value < 0 {
      let room = max_values - out.len()
      return Err(error.failure("column limit exceeded")) when count.value < -room
      let total = -count.value
      var j = 0
      while j < total {
        let item = read_sleb(data, pos)?
        pos = item.next
        out += [item.value]
        j = j + 1
      }
    } else {
      let run_value = read_uleb(data, pos)?
      pos = run_value.next
      let room = max_values - out.len()
      return Err(error.failure("column limit exceeded")) when run_value.value > room
      var j = 0
      while j < run_value.value {
        out += [null]
        j = j + 1
      }
    }
  }

  Ok(out)
}

pure decode_rle_string(data: Bytes, max_values: Int) -> Result[List[Str?], Error] {
  var out: List[Str?] = []
  var pos = 0
  while pos < data.len() {
    let count = read_sleb(data, pos)?
    pos = count.next
    if count.value > 0 {
      let room = max_values - out.len()
      return Err(error.failure("column limit exceeded")) when count.value > room
      let item = read_string(data, pos, MAX_KEY_BYTES)?
      pos = item.next
      var j = 0
      while j < count.value {
        out += [item.value]
        j = j + 1
      }
    } else if count.value < 0 {
      let room = max_values - out.len()
      return Err(error.failure("column limit exceeded")) when count.value < -room
      let total = -count.value
      var j = 0
      while j < total {
        let item = read_string(data, pos, MAX_KEY_BYTES)?
        pos = item.next
        out += [item.value]
        j = j + 1
      }
    } else {
      let run_value = read_uleb(data, pos)?
      pos = run_value.next
      let room = max_values - out.len()
      return Err(error.failure("column limit exceeded")) when run_value.value > room
      var j = 0
      while j < run_value.value {
        out += [null]
        j = j + 1
      }
    }
  }

  Ok(out)
}

pure decode_boolean(data: Bytes, max_values: Int) -> Result[List[Bool], Error] {
  var out = []
  var pos = 0
  var current = false
  while pos < data.len() {
    let count = read_uleb(data, pos)?
    pos = count.next
    let room = max_values - out.len()
    return Err(error.failure("column limit exceeded")) when count.value > room
    # Only the first run, of false, may be empty.
    return Err(error.failure("column encoding is not canonical")) when count.value == 0 and (current or ! out.is_empty())
    var j = 0
    while j < count.value {
      out += [current]
      j = j + 1
    }

    current = ! current
  }

  Ok(out)
}

# Automerge rebuilds the changes of a saved document. It writes each column one
# way, and only if it holds something, so any other form would no longer match
# the hash of its change.
pure check_runs(column: Bytes, values: List[Int?], signed_values: Bool) -> Result[Unit, Error] {
  let canonical = values |> any . != null and column == encode_rle(values, signed_values)?
  return Err(error.failure("column encoding is not canonical")) unless canonical
  Ok(())
}

## Decode a column of unsigned numbers with at most `max_values` rows.
export pure decode_uint_runs(column: Bytes, max_values: Int) -> Result[List[Int?], Error] {
  let values = decode_rle_uint(column, max_values)?
  check_runs(column, values, false)
  Ok(values)
}

## Decode a column of unsigned numbers. An absent column is all null.
export pure decode_uint_column(column: Bytes?, row_count: Int) -> Result[List[Int?], Error] {
  guard column != null else {
    return Ok(null_ints(row_count))
  }

  let values = decode_uint_runs(column, row_count)?
  return Err(error.failure("column row count mismatch")) when values.len() != row_count
  Ok(values)
}

## Decode a column of counters stored as differences. An absent column is all null.
export pure decode_delta_column(column: Bytes?, row_count: Int) -> Result[List[Int?], Error] {
  guard column != null else {
    return Ok(null_ints(row_count))
  }

  let deltas = decode_rle_signed(column, row_count)?
  check_runs(column, deltas, true)
  return Err(error.failure("column row count mismatch")) when deltas.len() != row_count
  var absolute = 0
  let out: List[Int?] = collect {
    for delta in deltas {
      if delta == null {
        yield null
      } else {
        absolute = add_checked(absolute, delta)?
        yield absolute
      }
    }
  }

  Ok(out)
}

## Encode a column of keys.
export pure encode_strings(values: List[Str?]) -> Result[Bytes, Error] {
  var index = 0
  let parts: List[Bytes] = collect {
    while index < values.len() {
      let current = values[index]
      var length = 1
      while index + length < values.len() and values[index + length] == current {
        length += 1
      }

      if current == null {
        yield encode_sleb(0)?
        yield encode_uleb(length)?
        index += length
      } else if length > 1 {
        yield encode_sleb(length)?
        yield encode_uleb(current.byte_len())?
        yield bytes.from_text(current)
        index += length
      } else {
        let start = index
        let items: List[Bytes] = collect {
          while index < values.len() {
            guard let item = values[index] else {
              break
            }
            break when index + 1 < values.len() and values[index + 1] == item
            yield encode_uleb(item.byte_len())?
            yield bytes.from_text(item)
            index += 1
          }
        }

        yield encode_sleb(start - index)?
        yield bytes.concat(items)
      }
    }
  }
  Ok(bytes.concat(parts))
}

## Decode a column of keys. An absent column is all null.
export pure decode_strings(column: Bytes?, row_count: Int) -> Result[List[Str?], Error] {
  guard column != null else {
    return Ok(null_strings(row_count))
  }

  let values = decode_rle_string(column, row_count)?
  return Err(error.failure("column row count mismatch")) when values.len() != row_count
  let canonical = values |> any . != null and column == encode_strings(values)?
  return Err(error.failure("column encoding is not canonical")) unless canonical
  Ok(values)
}

## Encode a column of flags.
export pure encode_booleans(values: List[Bool]) -> Result[Bytes, Error] {
  # Alternating run lengths, starting with false.
  var runs = [0]
  var current = false
  for value in values {
    if value != current {
      current = value
      runs += [0]
    }

    runs[runs.len() - 1] += 1
  }

  Ok(bytes.concat([encode_uleb(length)? for length in runs]))
}

## Decode a column of flags.
export pure decode_booleans(column: Bytes?, row_count: Int) -> Result[List[Bool], Error] {
  guard column != null else {
    return Err(error.failure("missing insert column"))
  }

  let values = decode_boolean(column, row_count)?
  return Err(error.failure("insert column row count mismatch")) when values.len() != row_count
  Ok(values)
}

## Read lowercase hex.
export pure hex_bytes(text: Str, byte_count: Int) -> Result[Bytes, Error] {
  return Err(error.failure("invalid hex length")) when text.byte_len() != byte_count * 2
  return Err(error.failure("invalid hex digit")) unless HEX.matches(text)
  let words = byte_count / 4
  let parts: List[Bytes] = collect {
    for word in range(words) {
      yield bytes.pack_be(f"0x{text.byte_slice(word * 8, 8)}" as Int, 4)?
    }

    for i in range(words * 4, byte_count) {
      yield bytes.pack_be(f"0x{text.byte_slice(i * 2, 2)}" as Int, 1)?
    }
  }
  Ok(bytes.concat(parts))
}

## Write an unsigned number.
export pure encode_uleb(value: Int) -> Result[Bytes, Error] {
  return Err(error.failure("invalid unsigned integer")) when value < 0
  var current = value
  let out = collect {
    loop {
      guard current >= 128 else {
        yield current
        break
      }

      yield current.bit_and(127) + 128
      current = current / 128
    }
  }
  bytes.from_ints(out)
}

## Write a signed number.
export pure encode_sleb(value: Int) -> Result[Bytes, Error] {
  var current = value
  let out = collect {
    loop {
      let byte = (current % 128 + 128) % 128
      current = (current - byte) / 128
      if (current == 0 and byte.bit_and(64) == 0) or (current == -1 and byte.bit_and(64) != 0) {
        yield byte
        break
      }

      yield byte + 128
    }
  }
  bytes.from_ints(out)
}

pure encode_rle_item(value: Int, signed_values: Bool) -> Result[Bytes, Error] {
  if signed_values {
    encode_sleb(value)
  } else {
    encode_uleb(value)
  }
}

## Encode a column of numbers.
export pure encode_rle(values: List[Int?], signed_values: Bool) -> Result[Bytes, Error] {
  var index = 0
  let parts: List[Bytes] = collect {
    while index < values.len() {
      let current = values[index]
      var repeat_count = 1
      while index + repeat_count < values.len() and values[index + repeat_count] == current {
        repeat_count = repeat_count + 1
      }

      if current == null {
        yield encode_sleb(0)?
        yield encode_uleb(repeat_count)?
        index = index + repeat_count
      } else if repeat_count > 1 {
        yield encode_sleb(repeat_count)?
        yield encode_rle_item(current, signed_values)?
        index = index + repeat_count
      } else {
        let items: List[Bytes] = collect {
          while index < values.len() {
            guard let item = values[index] else {
              break
            }
            break when index + 1 < values.len() and values[index + 1] == item
            yield encode_rle_item(item, signed_values)?
            index = index + 1
          }
        }

        yield encode_sleb(-items.len())?
        yield bytes.concat(items)
      }
    }
  }
  Ok(bytes.concat(parts))
}

## Encode a column of counters as differences.
export pure encode_delta(values: List[Int?]) -> Result[Bytes, Error] {
  var previous = 0
  let deltas: List[Int?] = collect {
    for value in values {
      if value == null {
        yield null
      } else {
        yield value - previous
        previous = value
      }
    }
  }
  encode_rle(deltas, true)
}

## Encode a column that repeats one key.
export pure encode_key_column(value: Str, count: Int) -> Result[Bytes, Error] {
  return Err(error.failure("invalid operation count")) when count <= 0
  let raw = bytes.from_text(value)
  let prefix = if count == 1 {
    encode_sleb(-1)?
  } else {
    encode_sleb(count)?
  }
  Ok(bytes.concat([prefix, encode_uleb(raw.len())?, raw]))
}

## One change without its operations. Hashes and actors are lowercase hex.
## `others` are the actors besides the author that the columns refer to.
export type Envelope = {
  dependencies: List[Str],
  actor: Str,
  seq: Int,
  start_op: Int,
  time: Int,
  message: Str,
  others: List[Str],
  columns: List[Column],
}

## An envelope read from bytes, with the change's hash.
export type Opened = {envelope: Envelope, hash: Str}

pure read_actor(data: Bytes, pos: Int) -> Result[TextRead, Error] {
  let actor = read_length_bytes(data, pos, MAX_ACTOR_BYTES)?
  return Err(error.failure("empty actor id")) when actor.value.is_empty()
  Ok({value: actor.value.hex(), next: actor.next})
}

## Divide a file into its chunks, by the lengths they state. Chunk types and checksums are
## for `open` to check.
export pure split(data: Bytes, limit: Int) -> Result[List[Bytes], Error] {
  var chunks = []
  var start = 0
  while start < data.len() {
    return Err(error.failure("too many chunks")) when chunks.len() == limit
    return Err(error.failure("truncated change header")) when data.len() - start < 10
    return Err(error.failure("invalid change magic")) when data.slice(start, 4) != b"\x85oJ\x83"
    let length = read_uleb(data, start + 9)?
    return Err(error.failure("truncated change")) when length.value > data.len() - length.next
    let end = length.next + length.value
    chunks += [data[start..end]]
    start = end
  }

  Ok(chunks)
}

## Read the frame of one uncompressed change of at most `limit` bytes.
export pure open(data: Bytes, limit: Int) -> Result[Opened, Error] {
  return Err(error.failure("change limit exceeded")) when data.len() > limit
  return Err(error.failure("truncated change header")) when data.len() < 10
  return Err(error.failure("invalid change magic")) unless data.starts_with(b"\x85oJ\x83")
  return Err(error.failure("compressed changes unsupported")) when data.byte_at(8) == 2
  return Err(error.failure("unsupported chunk type")) when data.byte_at(8) != 1
  let length = read_uleb(data, 9)?
  return Err(error.failure("change length mismatch")) when length.value != data.len() - length.next
  let hash = data[8..].sha256().hex()
  return Err(error.failure("invalid change checksum")) when data[4..8].hex() != hash.byte_slice(0, 8)

  let body = data.slice(length.next, length.value)
  let dependency_count = read_uleb(body, 0)?
  return Err(error.failure("dependency limit exceeded")) when dependency_count.value > MAX_DEPENDENCIES
  var pos = dependency_count.next + dependency_count.value * 32
  return Err(error.failure("truncated change")) when pos > body.len()
  let dependencies = [body.slice(dependency_count.next + i * 32, 32).hex() for i in range(dependency_count.value)]
  let actor = read_actor(body, pos)?
  let seq = read_uleb(body, actor.next)?
  let start_op = read_uleb(body, seq.next)?
  return Err(error.failure("invalid start op")) when start_op.value <= 0 or start_op.value > MAX_COUNTER
  let time = read_sleb(body, start_op.next)?
  let message = read_length_bytes(body, time.next, MAX_MESSAGE_BYTES)?
  let message_text = if let Ok(text) = message.value.utf8() {
    text
  } else {
    return Err(error.failure("invalid UTF-8 message"))
  }
  let other_count = read_uleb(body, message.next)?
  return Err(error.failure("actor limit exceeded")) when other_count.value > MAX_ACTORS
  pos = other_count.next
  var last_other = ""
  let others = collect {
    for _ in range(other_count.value) {
      let other = read_actor(body, pos)?
      # Automerge lists the other actors once each, in ascending order.
      return Err(error.failure("invalid actor table")) when other.value <= last_other or other.value == actor.value
      last_other = other.value
      pos = other.next
      yield other.value
    }
  }

  let column_count = read_uleb(body, pos)?
  return Err(error.failure("column limit exceeded")) when column_count.value > MAX_COLUMNS
  pos = column_count.next
  var previous = -1
  let specs = collect {
    for _ in range(column_count.value) {
      let spec = read_uleb(body, pos)?
      let size = read_uleb(body, spec.next)?
      pos = size.next
      return Err(error.failure("compressed columns unsupported")) when spec.value.bit_and(8) != 0
      return Err(error.failure("unsupported mark")) when spec.value == COL_EXPAND or spec.value == COL_MARK_NAME
      return Err(error.failure("invalid change columns")) when spec.value <= previous or ! known_column(spec.value)
      return Err(error.failure("empty change column")) when size.value == 0
      previous = spec.value
      yield SpecLen(spec: spec.value, length: size.value)
    }
  }
  let columns = collect {
    for item in specs {
      return Err(error.failure("column range overflow")) when item.length > body.len() - pos
      yield Column(item.spec, body.slice(pos, item.length))
      pos += item.length
    }
  }
  return Err(error.failure("unsupported extra bytes")) when pos != body.len()
  Ok({
    envelope: {
      dependencies: dependencies,
      actor: actor.value,
      seq: seq.value,
      start_op: start_op.value,
      time: time.value,
      message: message_text,
      others: others,
      columns: columns,
    },
    hash: hash,
  })
}

## Write the frame of a change around checked columns. The caller reads the
## result back with `open`, which finds whatever is wrong with the envelope.
export pure frame(envelope: Envelope) -> Result[Bytes, Error] {
  let {dependencies, actor, seq, start_op, time, message, others, columns} = envelope
  let raw_message = bytes.from_text(message)
  var parts: List[Bytes] = [encode_uleb(dependencies.len())?]
  for dependency in dependencies {
    parts += [hex_bytes(dependency, 32)?]
  }

  parts += [
    encode_uleb(actor.byte_len() / 2)?,
    hex_bytes(actor, actor.byte_len() / 2)?,
    encode_uleb(seq)?,
    encode_uleb(start_op)?,
    encode_sleb(time)?,
    encode_uleb(raw_message.len())?,
    raw_message,
    encode_uleb(others.len())?,
  ]
  for other in others {
    parts += [encode_uleb(other.byte_len() / 2)?, hex_bytes(other, other.byte_len() / 2)?]
  }

  parts += [encode_uleb(columns.len())?]
  for column in columns {
    parts += [encode_uleb(column.spec)?, encode_uleb(column.data.len())?]
  }

  for column in columns {
    parts += [column.data]
  }

  let body = bytes.concat(parts)
  let payload = bytes.concat([b"\x01", encode_uleb(body.len())?, body])
  let checksum = hex_bytes(payload.sha256().hex().byte_slice(0, 8), 4)?
  Ok(bytes.concat([b"\x85oJ\x83", checksum, payload]))
}
