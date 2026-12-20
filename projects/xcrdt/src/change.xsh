##! Bounded Automerge binary change import for root scalar string writes.
##! Decodes the columnar change chunk emitted by Automerge getChanges. The
##! supported subset is one or more root map puts of scalar string values in
##! a single change targeting one property key; list elements, objects,
##! counters, marks, compressed chunks, extra_bytes and other value types are
##! rejected with an error. Import state keeps independent per-key registers,
##! verifies actor sequence continuity and full dependency hashes, accepts
##! duplicate replay and rejects forks and missing dependencies.
use document

const MAX_CHANGE_BYTES = 1048576
const MAX_OPERATIONS = 256
const MAX_DEPENDENCIES = 1024
const MAX_ACTORS = 256
const MAX_COLUMNS = 32
const MAX_STRING_BYTES = 4096
const MAX_PREDECESSORS = 16

const COL_OBJ_ACTOR = 1
const COL_OBJ_COUNTER = 2
const COL_KEY_ACTOR = 17
const COL_KEY_COUNTER = 19
const COL_KEY_STRING = 21
const COL_INSERT = 52
const COL_ACTION = 66
const COL_VALUE_META = 86
const COL_VALUE = 87
const COL_PRED_COUNT = 112
const COL_PRED_ACTOR = 113
const COL_PRED_COUNTER = 115
const COL_EXPAND = 148
const COL_MARK_NAME = 165

## String writes to a single root map key.
export type ScalarEdits = {key: Str, writes: List[document.Write]}

## Creation of a root list with its Automerge object ID.
export type ListCreation = {key: Str, object: document.Id}

## Ordered insertions targeting a previously created list.
export type ListEdits = {object: document.Id, inserts: List[document.ListInsert]}

## The changes supported in a single imported chunk.
export enum Operation {
    SetValues(ScalarEdits),
    MakeList(ListCreation),
    InsertValues(ListEdits),
}

## A decoded change projected to the root map property it writes or the root
## list it creates, or to scalar string insertions into one existing list.
## `hash` and `dependencies` are full 32-byte SHA-256 digests in hex.
export type Decoded = {
  operation: Operation,
  hash: Str,
  actor: Int,
  seq: Int,
  dependencies: List[Str],
}

## Input for encoding one single-actor root map scalar string change. `edits`
## carries one property key and one or more string writes with contiguous
## operation counters starting at the first write counter. `timestamp` is the
## integer change time in seconds as reported by Automerge. Dependencies are
## full 32-byte SHA-256 digests in lowercase hex.
export type ChangeSpec = {
  actor: Int,
  seq: Int,
  timestamp: Int,
  dependencies: List[Str],
  edits: ScalarEdits,
}

## Verified metadata retained for one imported change.
export type ChangeRecord = {key: Str, actor: Int, seq: Int, dependencies: List[Str]}

## Import state: independent scalar registers per map key, independent list
## sequences per list key, imported change records by full hash, actor sequence
## to change hash mapping, latest sequence per actor and originating changes for list objects and insertions.
export type State = {
  registers: Map[document.Document],
  changes: Map[ChangeRecord],
  actor_seqs: Map[Str],
  actor_latest: Map[Int],
  lists: Map[document.ListDocument],
  list_objects: Map[Str],
  list_inserts: Map[Str],
}

type IntRead = {value: Int, next: Int}

type BytesRead = {value: Bytes, next: Int}

type TextRead = {value: Str, next: Int}

type SpecLen = {spec: Int, length: Int}

type Column = {spec: Int, data: Bytes}

pure empty_bytes() -> Bytes {
  bytes.from_text("")
}

pure pow2(n: Int) -> Int {
  var result = 1
  var i = 0
  while i < n {
    result = result * 2
    i = i + 1
  }

  result
}

pure add_checked(a: Int, b: Int) -> Result[Int, Error] {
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

pure read_uleb(data: Bytes, pos: Int) -> Result[IntRead, Error] {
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

pure read_sleb(data: Bytes, pos: Int) -> Result[IntRead, Error] {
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

pure read_single_actor(data: Bytes, pos: Int) -> Result[IntRead, Error] {
  let length = read_uleb(data, pos)?
  return Err(error.failure("unsupported actor id")) when length.value != 1
  let actor = read_byte(data, length.next)?
  Ok({value: actor, next: length.next + 1})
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

pure find_column(columns: List[Column], spec: Int) -> Bytes? {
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
    or spec == COL_EXPAND
    or spec == COL_MARK_NAME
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

pure null_ids(count: Int) -> List[document.Id?] {
  let out: List[document.Id?] = collect {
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
      let item = read_string(data, pos, MAX_STRING_BYTES)?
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
        let item = read_string(data, pos, MAX_STRING_BYTES)?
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
    var j = 0
    while j < count.value {
      out += [current]
      j = j + 1
    }

    current = ! current
  }

  Ok(out)
}

pure decode_uint_column(column: Bytes?, row_count: Int) -> Result[List[Int?], Error] {
  guard column != null else {
    return Ok(null_ints(row_count))
  }

  let values = decode_rle_uint(column, row_count)?
  return Err(error.failure("column row count mismatch")) when values.len() != row_count
  Ok(values)
}

pure decode_delta_column(column: Bytes?, row_count: Int) -> Result[List[Int?], Error] {
  guard column != null else {
    return Ok(null_ints(row_count))
  }

  let deltas = decode_rle_signed(column, row_count)?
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

pure decode_string_column(column: Bytes?, row_count: Int) -> Result[List[Str?], Error] {
  guard column != null else {
    return Ok(null_strings(row_count))
  }

  let values = decode_rle_string(column, row_count)?
  return Err(error.failure("column row count mismatch")) when values.len() != row_count
  Ok(values)
}

pure resolve_actor(index: Int, author: Int, others: List[Int]) -> Result[Int, Error] {
  return Ok(author) when index == 0
  return Err(error.failure("invalid actor index")) when index < 0 or index > others.len()
  Ok(others[index - 1])
}

pure chunk_digest(payload: Bytes) -> Str {
  payload.sha256().hex()
}

## Decode one uncompressed Automerge change chunk containing only root map
## scalar string puts. Returns the property key and writes in operation order.
export pure decode(data: Bytes) -> Result[Decoded, Error] {
  return Err(error.failure("change limit exceeded")) when data.len() > MAX_CHANGE_BYTES
  return Err(error.failure("truncated change header")) when data.len() < 10
  let bad_magic = (data.byte_at(0) ?? -1) != 133
    or (data.byte_at(1) ?? -1) != 111
    or (data.byte_at(2) ?? -1) != 74
    or (data.byte_at(3) ?? -1) != 131
  return Err(error.failure("invalid change magic")) when bad_magic
  return Err(error.failure("unsupported chunk type")) when (data.byte_at(8) ?? -1) != 1

  let length = read_uleb(data, 9)?
  return Err(error.failure("change limit exceeded")) when length.value > MAX_CHANGE_BYTES or length.next > data.len()
  return Err(error.failure("change length mismatch")) when length.value != data.len() - length.next
  let checksum = data.slice(4, 4).hex()
  let digest = chunk_digest(data.slice(8, data.len() - 8))
  return Err(error.failure("invalid change checksum")) when checksum != digest.byte_slice(0, 8)

  let body = data.slice(length.next, length.value)
  var pos = 0
  let dependencies = read_uleb(body, pos)?
  return Err(error.failure("dependency limit exceeded")) when dependencies.value > MAX_DEPENDENCIES
  let dependency_bytes = dependencies.value * 32
  return Err(error.failure("truncated change")) when dependencies.next > body.len() or dependency_bytes > body.len() - dependencies.next
  var di = 0
  let dependency_hashes = collect {
    while di < dependencies.value {
      yield body.slice(dependencies.next + di * 32, 32).hex()
      di = di + 1
    }
  }
  pos = dependencies.next + dependency_bytes
  let author_read = read_single_actor(body, pos)?
  pos = author_read.next
  let author = author_read.value
  let sequence = read_uleb(body, pos)?
  pos = sequence.next
  let start_op = read_uleb(body, pos)?
  pos = start_op.next
  return Err(error.failure("invalid start op")) when start_op.value <= 0
  let timestamp = read_sleb(body, pos)?
  pos = timestamp.next
  let message = read_length_bytes(body, pos, MAX_CHANGE_BYTES)?
  pos = message.next
  return Err(error.failure("invalid UTF-8 message")) when message.value.utf8() is Err(_)
  let other_count = read_uleb(body, pos)?
  pos = other_count.next
  return Err(error.failure("actor limit exceeded")) when other_count.value > MAX_ACTORS
  var oi = 0
  let others = collect {
    while oi < other_count.value {
      let other = read_single_actor(body, pos)?
      pos = other.next
      yield other.value
      oi = oi + 1
    }
  }

  let column_count = read_uleb(body, pos)?
  pos = column_count.next
  return Err(error.failure("column limit exceeded")) when column_count.value > MAX_COLUMNS
  var previous = -1
  var ci = 0
  let specs = collect {
    while ci < column_count.value {
      let spec = read_uleb(body, pos)?
      pos = spec.next
      let length_read = read_uleb(body, pos)?
      pos = length_read.next
      return Err(error.failure("compressed columns unsupported")) when spec.value.bit_and(8) != 0
      return Err(error.failure("invalid change columns")) when spec.value <= previous or ! known_column(spec.value)
      previous = spec.value
      yield SpecLen(spec: spec.value, length: length_read.value)
      ci = ci + 1
    }
  }

  let available = body.len() - pos
  var remaining = available
  var offset = pos
  let columns = collect {
    for item in specs {
      return Err(error.failure("column range overflow")) when item.length > remaining
      let column = Column(item.spec, body.slice(offset, item.length))
      offset = offset + item.length
      remaining = remaining - item.length
      yield column
    }
  }

  return Err(error.failure("unsupported extra bytes")) when remaining != 0
  let empty_data = empty_bytes()
  let action_column = find_column(columns, COL_ACTION)
  return Err(error.failure("missing action column")) when action_column == null
  let actions = decode_rle_uint(action_column, MAX_OPERATIONS)?
  return Err(error.failure("change has no operations")) when actions.is_empty()
  let op_count = actions.len()
  var has_make_list = false
  var has_set = false
  for action in actions {
    guard let value = action else {
      return Err(error.failure("unexpected null action"))
    }
    if value == 2 {
      has_make_list = true
    } else if value == 1 {
      has_set = true
    } else {
      return Err(error.failure("unsupported operation action"))
    }
  }

  return Err(error.failure("unsupported mixed operations")) when has_make_list and has_set
  let obj_actor_column = find_column(columns, COL_OBJ_ACTOR)
  let obj_counter_column = find_column(columns, COL_OBJ_COUNTER)
  let obj_actor_missing = obj_actor_column == null
  let obj_counter_missing = obj_counter_column == null
  return Err(error.failure("invalid object columns")) when obj_actor_missing != obj_counter_missing
  var objects: List[document.Id?] = null_ids(op_count)
  if obj_actor_column != null {
    let obj_actors = decode_uint_column(obj_actor_column, op_count)?
    let obj_counters = decode_uint_column(obj_counter_column, op_count)?
    objects = collect {
      var index = 0
      while index < op_count {
        let actor_index = obj_actors[index]
        let counter = obj_counters[index]
        if actor_index == null {
          if counter != null {
            return Err(error.failure("invalid object columns")) when counter != 0
          }

          yield null
        } else {
          guard counter != null else {
            return Err(error.failure("invalid object columns"))
          }
          return Err(error.failure("invalid object columns")) when counter <= 0
          let actor = resolve_actor(actor_index, author, others)?
          yield document.Id(actor:, counter:)
        }

        index = index + 1
      }
    }
  }

  let key_actors = decode_uint_column(find_column(columns, COL_KEY_ACTOR), op_count)?
  let key_counters = decode_delta_column(find_column(columns, COL_KEY_COUNTER), op_count)?
  let key_strings = decode_string_column(find_column(columns, COL_KEY_STRING), op_count)?
  var chosen_key = ""
  var has_prop_key = false
  var has_seq_key = false
  var i = 0
  let seq_keys: List[document.Id?] = collect {
    while i < op_count {
      let actor_index = key_actors[i]
      let counter = key_counters[i]
      let key = key_strings[i]
      if key != null {
        if actor_index != null or counter != null {
          return Err(error.failure("invalid key columns"))
        }

        if has_prop_key {
          return Err(error.failure("unsupported multiple keys")) when key != chosen_key
        } else {
          chosen_key = key
          has_prop_key = true
        }

        yield null
      } else {
        guard counter != null else {
          return Err(error.failure("invalid key columns"))
        }
        if actor_index == null {
          guard counter == 0 else {
            return Err(error.failure("invalid key columns"))
          }
          has_seq_key = true
          yield null
        } else {
          guard counter > 0 else {
            return Err(error.failure("invalid key columns"))
          }
          let actor = resolve_actor(actor_index, author, others)?
          has_seq_key = true
          yield document.Id(actor:, counter:)
        }
      }

      i = i + 1
    }
  }

  let insert_column = find_column(columns, COL_INSERT)
  return Err(error.failure("missing insert column")) when insert_column == null
  let insert_flags = decode_boolean(insert_column, op_count)?
  return Err(error.failure("insert column row count mismatch")) when insert_flags.len() != op_count
  var has_insert_flag = false
  var has_plain_flag = false
  for inserted in insert_flags {
    if inserted {
      has_insert_flag = true
    } else {
      has_plain_flag = true
    }
  }

  return Err(error.failure("unsupported mixed insert flags")) when has_insert_flag and has_plain_flag
  var root_objects = 0
  var child_objects = 0
  var chosen_object: document.Id? = null
  for obj in objects {
    if obj == null {
      root_objects = root_objects + 1
    } else {
      let object_id = obj
      child_objects = child_objects + 1
      if chosen_object == null {
        chosen_object = object_id
      } else {
        return Err(error.failure("unsupported multiple objects")) when chosen_object != object_id
      }
    }
  }

  if has_make_list {
    return Err(error.failure("unsupported list creation")) when ! has_prop_key or has_seq_key
    return Err(error.failure("unsupported list creation")) when has_insert_flag or child_objects != 0
    return Err(error.failure("unsupported list creation")) when op_count != 1
  } else if has_seq_key {
    return Err(error.failure("unsupported list insert")) when has_prop_key or ! has_insert_flag
    return Err(error.failure("unsupported list insert")) when root_objects != 0
    return Err(error.failure("unsupported list insert")) when chosen_object == null
  } else {
    return Err(error.failure("unsupported list insert")) when has_insert_flag
    return Err(error.failure("unsupported non-root object")) when child_objects != 0
    return Err(error.failure("unsupported key")) when ! has_prop_key
  }

  let value_meta_column = find_column(columns, COL_VALUE_META)
  return Err(error.failure("missing value metadata column")) when value_meta_column == null
  let metas = decode_rle_uint(value_meta_column, op_count)?
  return Err(error.failure("value metadata row count mismatch")) when metas.len() != op_count
  let raw = find_column(columns, COL_VALUE) ?? empty_data
  var raw_offset = 0
  let values = collect {
    var index = 0
    while index < op_count {
      guard let meta = metas[index] else {
        return Err(error.failure("unexpected null value metadata"))
      }
      if has_make_list {
        return Err(error.failure("invalid list value metadata")) when meta != 0
        yield ""
      } else {
        return Err(error.failure("unsupported value type")) when meta.bit_and(15) != 6
        let size = meta / 16
        return Err(error.failure("write limit exceeded")) when size > MAX_STRING_BYTES
        return Err(error.failure("truncated value column")) when raw_offset > raw.len() or size > raw.len() - raw_offset
        if let Ok(text) = raw.slice(raw_offset, size).utf8() {
          raw_offset = raw_offset + size
          yield text
        } else {
          return Err(error.failure("invalid UTF-8 string value"))
        }
      }

      index = index + 1
    }
  }

  return Err(error.failure("value column length mismatch")) when raw_offset != raw.len()
  let predecessor_count_column = find_column(columns, COL_PRED_COUNT)
  return Err(error.failure("missing predecessor count column")) when predecessor_count_column == null
  let predecessor_counts_opt = decode_rle_uint(predecessor_count_column, op_count)?
  return Err(error.failure("predecessor count row count mismatch")) when predecessor_counts_opt.len() != op_count
  var total_predecessors = 0
  let predecessor_counts = collect {
    var index = 0
    while index < op_count {
      guard let count = predecessor_counts_opt[index] else {
        return Err(error.failure("unexpected null predecessor count"))
      }
      return Err(error.failure("write limit exceeded")) when count > MAX_PREDECESSORS
      total_predecessors = total_predecessors + count
      yield count
      index = index + 1
    }
  }

  if has_make_list or has_seq_key {
    return Err(error.failure("unsupported list predecessor")) when total_predecessors != 0
  }

  let predecessor_actor_column = find_column(columns, COL_PRED_ACTOR)
  let predecessor_counter_column = find_column(columns, COL_PRED_COUNTER)
  var predecessor_actors = []
  var predecessor_counters = []
  if total_predecessors > 0 {
    return Err(error.failure("missing predecessor columns")) when predecessor_actor_column == null or predecessor_counter_column == null
    predecessor_actors = decode_uint_column(predecessor_actor_column, total_predecessors)?
    predecessor_counters = decode_delta_column(predecessor_counter_column, total_predecessors)?
  } else {
    let actor_bytes = predecessor_actor_column ?? empty_data
    let counter_bytes = predecessor_counter_column ?? empty_data
    return Err(error.failure("predecessor column length mismatch")) when ! actor_bytes.is_empty()
    return Err(error.failure("predecessor column length mismatch")) when ! counter_bytes.is_empty()
  }

  var predecessors_by_op = []
  var cursor = 0
  i = 0
  while i < op_count {
    let count = predecessor_counts[i]
    let predecessors: List[document.Id] = collect {
      var j = 0
      while j < count {
        guard let actor_index = predecessor_actors[cursor] else {
          return Err(error.failure("unexpected null predecessor"))
        }
        guard let counter = predecessor_counters[cursor] else {
          return Err(error.failure("unexpected null predecessor"))
        }
        let actor = resolve_actor(actor_index, author, others)?
        return Err(error.failure("invalid predecessor counter")) when counter <= 0
        yield document.Id(actor:, counter:)
        cursor = cursor + 1
        j = j + 1
      }
    }
    predecessors_by_op += [predecessors]
    i = i + 1
  }

  return Err(error.failure("predecessor column length mismatch")) when cursor != total_predecessors
  let expand_column = find_column(columns, COL_EXPAND)
  if expand_column != null {
    let expands = decode_boolean(expand_column, op_count)?
    return Err(error.failure("expand column row count mismatch")) when expands.len() != op_count
    for expanded in expands {
      guard ! expanded else {
        return Err(error.failure("unsupported mark expansion"))
      }
    }
  }

  let mark_column = find_column(columns, COL_MARK_NAME)
  if mark_column != null {
    let marks = decode_rle_string(mark_column, op_count)?
    return Err(error.failure("mark name row count mismatch")) when marks.len() != op_count
    for mark in marks {
      guard mark == null else {
        return Err(error.failure("unsupported mark"))
      }
    }
  }

  if has_make_list {
    let list_object = document.Id(actor: author, counter: start_op.value)
    return Ok(
      Decoded(
        operation: MakeList(ListCreation(key: chosen_key, object: list_object)),
        hash: digest,
        actor: author,
        seq: sequence.value,
        dependencies: dependency_hashes,
      ),
    )
  } else if has_seq_key {
    guard let target = chosen_object else {
      return Err(error.failure("invalid list object"))
    }
    let list_inserts = collect {
      var index = 0
      while index < op_count {
        let counter = add_checked(start_op.value, index)?
        let after = seq_keys[index]
        yield document.ListInsert(actor: author, counter:, after:, value: values[index])
        index = index + 1
      }
    }
    return Ok(
      Decoded(
        operation: InsertValues(ListEdits(object: target, inserts: list_inserts)),
        hash: digest,
        actor: author,
        seq: sequence.value,
        dependencies: dependency_hashes,
      ),
    )
  }

  let writes = collect {
    var index = 0
    while index < op_count {
      let counter = add_checked(start_op.value, index)?
      yield document.Write(actor: author, counter:, value: values[index], predecessors: predecessors_by_op[index])
      index = index + 1
    }
  }

  Ok(
    Decoded(
      operation: SetValues(ScalarEdits(key: chosen_key, writes:)),
      hash: digest,
      actor: author,
      seq: sequence.value,
      dependencies: dependency_hashes,
    ),
  )
}

pure hex_digit_value(byte: Int) -> Result[Int, Error] {
  if byte >= 48 and byte <= 57 {
    Ok(byte - 48)
  } else if byte >= 97 and byte <= 102 {
    Ok(byte - 87)
  } else {
    Err(error.failure("invalid hex digit"))
  }
}

pure hex_bytes(text: Str, byte_count: Int) -> Result[Bytes, Error] {
  return Err(error.failure("invalid hex length")) when text.byte_len() != byte_count * 2
  let digits: List[Int] = collect {
    var index = 0
    while index < byte_count {
      let high = hex_digit_value(text.byte_at(index * 2) ?? -1)?
      let low = hex_digit_value(text.byte_at(index * 2 + 1) ?? -1)?
      yield high * 16 + low
      index = index + 1
    }
  }
  bytes.from_ints(digits)
}

pure encode_uleb(value: Int) -> Result[Bytes, Error] {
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

pure encode_sleb(value: Int) -> Result[Bytes, Error] {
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

pure encode_rle(values: List[Int], signed_values: Bool) -> Result[Bytes, Error] {
  var index = 0
  let parts: List[Bytes] = collect {
    while index < values.len() {
      let current = values[index]
      var repeat_count = 1
      while index + repeat_count < values.len() and values[index + repeat_count] == current {
        repeat_count = repeat_count + 1
      }

      if repeat_count > 1 {
        yield encode_sleb(repeat_count)?
        yield encode_rle_item(current, signed_values)?
        index = index + repeat_count
      } else {
        var end = index
        while end < values.len() {
          let repeated = end + 1 < values.len() and values[end + 1] == values[end]
          break when repeated
          end = end + 1
        }

        let count = end - index
        yield encode_sleb(-count)?
        var cursor = index
        while cursor < end {
          yield encode_rle_item(values[cursor], signed_values)?
          cursor = cursor + 1
        }

        index = end
      }
    }
  }
  Ok(bytes.concat(parts))
}

pure encode_key_column(value: Str, count: Int) -> Result[Bytes, Error] {
  return Err(error.failure("invalid operation count")) when count <= 0
  let raw = bytes.from_text(value)
  let prefix = if count == 1 {
    encode_sleb(-1)?
  } else {
    encode_sleb(count)?
  }
  Ok(bytes.concat([prefix, encode_uleb(raw.len())?, raw]))
}

## Encode one uncompressed single-actor root map scalar string change. Supports
## one property key, one or more scalar string puts with contiguous counters
## starting at the first write counter, no other actors, no message, empty or
## 32-byte lowercase hex dependency digests and same-actor predecessors sorted
## by ascending counter. Unsupported or unbounded inputs return an error and
## the result is validated through the shared decoder. Later changes require
## dependencies. Only import can verify continuity against actual history.
export pure encode(spec: ChangeSpec) -> Result[Bytes, Error] {
  return Err(error.failure("invalid actor id")) when spec.actor < 0 or spec.actor > 255
  return Err(error.failure("invalid actor sequence")) when spec.seq <= 0
  return Err(error.failure("missing actor history")) when spec.seq > 1 and spec.dependencies.is_empty()
  let edits = spec.edits
  return Err(error.failure("key limit exceeded")) when edits.key.byte_len() > MAX_STRING_BYTES
  return Err(error.failure("change has no operations")) when edits.writes.is_empty()
  return Err(error.failure("operation limit exceeded")) when edits.writes.len() > MAX_OPERATIONS
  return Err(error.failure("dependency limit exceeded")) when spec.dependencies.len() > MAX_DEPENDENCIES
  let dependency_parts = [hex_bytes(dependency, 32)? for dependency in spec.dependencies]

  let start_op = edits.writes[0].counter
  return Err(error.failure("invalid operation counter")) when start_op <= 0
  let metas: List[Int] = collect {
    for write in edits.writes {
      yield write.value.byte_len() * 16 + 6
    }
  }
  let actions: List[Int] = collect {
    for _ in edits.writes {
      yield 1
    }
  }
  var value_parts = []
  var predecessor_counts = []
  var predecessor_actors = []
  var predecessor_deltas = []
  var previous_counter = 0
  var index = 0
  while index < edits.writes.len() {
    let write = edits.writes[index]
    return Err(error.failure("unsupported multiple actors")) when write.actor != spec.actor
    let expected_counter = add_checked(start_op, index)?
    return Err(error.failure("non-contiguous operation counters")) when write.counter != expected_counter
    return Err(error.failure("write limit exceeded")) when write.value.byte_len() > MAX_STRING_BYTES
    return Err(error.failure("predecessor limit exceeded")) when write.predecessors.len() > MAX_PREDECESSORS
    predecessor_counts += [write.predecessors.len()]
    for predecessor in write.predecessors {
      return Err(error.failure("unsupported predecessor actor")) when predecessor.actor != spec.actor
      return Err(error.failure("invalid predecessor")) when predecessor.counter <= 0 or predecessor.counter >= write.counter
      return Err(error.failure("unsupported predecessor order")) when predecessor.counter <= previous_counter
      predecessor_deltas += [predecessor.counter - previous_counter]
      predecessor_actors += [0]
      previous_counter = predecessor.counter
    }

    value_parts += [bytes.from_text(write.value)]
    index = index + 1
  }

  let key_column = encode_key_column(edits.key, edits.writes.len())?
  let insert_column = encode_uleb(edits.writes.len())?
  let action_column = encode_rle(actions, false)?
  let value_meta_column = encode_rle(metas, false)?
  let raw_values = bytes.concat(value_parts)
  let predecessor_count_column = encode_rle(predecessor_counts, false)?
  let predecessor_actor_column = encode_rle(predecessor_actors, false)?
  let predecessor_counter_column = encode_rle(predecessor_deltas, true)?
  let columns: List[Column] = collect {
    yield Column(COL_KEY_STRING, key_column)
    yield Column(COL_INSERT, insert_column)
    yield Column(COL_ACTION, action_column)
    yield Column(COL_VALUE_META, value_meta_column)
    yield Column(COL_VALUE, raw_values) unless raw_values.is_empty()
    yield Column(COL_PRED_COUNT, predecessor_count_column)
    if ! predecessor_actors.is_empty() {
      yield Column(COL_PRED_ACTOR, predecessor_actor_column)
      yield Column(COL_PRED_COUNTER, predecessor_counter_column)
    }
  }

  var body_parts: List[Bytes] = [
    encode_uleb(spec.dependencies.len())?,
    @dependency_parts,
    bytes.from_ints([1, spec.actor])?,
    encode_uleb(spec.seq)?,
    encode_uleb(start_op)?,
    encode_sleb(spec.timestamp)?,
    encode_uleb(0)?,
    encode_uleb(0)?,
    encode_uleb(columns.len())?,
  ]
  for column in columns {
    body_parts += [encode_uleb(column.spec)?, encode_uleb(column.data.len())?]
  }

  for column in columns {
    body_parts += [column.data]
  }

  let body = bytes.concat(body_parts)
  let payload = bytes.concat([bytes.from_ints([1])?, encode_uleb(body.len())?, body])
  let checksum = hex_bytes(chunk_digest(payload).byte_slice(0, 8), 4)?
  let magic = bytes.from_ints([133, 111, 74, 131])?
  let chunk = bytes.concat([magic, checksum, payload])
  return Err(error.failure("change limit exceeded")) when chunk.len() > MAX_CHANGE_BYTES
  let _ = decode(chunk)?
  Ok(chunk)
}

## Encode a new single-actor first change assigning one root map string.
export pure encode_first(actor: Int, key: Str, value: Str, timestamp: Int) -> Result[Bytes, Error] {
  encode(
    ChangeSpec(
      actor:,
      seq: 1,
      timestamp:,
      dependencies: [],
      edits: ScalarEdits(key:, writes: [document.Write(actor:, counter: 1, value:, predecessors: [])]),
    ),
  )
}

## Encode an overwrite of a single-write scalar map change from the same actor.
## The new change depends on the previous chunk hash, continues the actor
## sequence and replaces the previous write with one predecessor reference.
export pure encode_overwrite(previous: Bytes, actor: Int, value: Str, timestamp: Int) -> Result[Bytes, Error] {
  let decoded = decode(previous)?
  if let .SetValues(edits) = decoded.operation {
    return Err(error.failure("unsupported multiple actors")) when decoded.actor != actor
    return Err(error.failure("unsupported overwrite source")) when edits.writes.len() != 1
    let prior = edits.writes[0]
    return Err(error.failure("unsupported multiple actors")) when prior.actor != decoded.actor
    let next_counter = add_checked(prior.counter, 1)?
    let next_seq = add_checked(decoded.seq, 1)?
    encode(
      ChangeSpec(
        actor:,
        seq: next_seq,
        timestamp:,
        dependencies: [decoded.hash],
        edits: ScalarEdits(
          key: edits.key,
          writes: [
            document.Write(
              actor:,
              counter: next_counter,
              value:,
              predecessors: [
                document.Id(actor: decoded.actor, counter: prior.counter),
              ],
            ),
          ],
        ),
      ),
    )
  } else {
    Err(error.failure("unsupported overwrite source"))
  }
}

pure depends_on(target: Str, start: List[Str], changes: Map[ChangeRecord]) -> Bool {
  var pending = start
  var seen = []
  var cursor = 0
  while cursor < pending.len() {
    let current = pending[cursor]
    cursor = cursor + 1
    return true when current == target
    if ! (current in seen) {
      seen = [@seen, current]
      if let Ok(record) = changes.get(current) {
        for dependency in record.dependencies {
          pending += [dependency]
        }
      }
    }
  }

  false
}

## Create an empty keyed import state.
export pure empty() -> State {
  {registers: {}, changes: {}, actor_seqs: {}, actor_latest: {}, lists: {}, list_objects: {}, list_inserts: {}}
}

## Return the register for one property key, or an empty register if absent.
export pure register(state: State, key: Str) -> document.Document {
  state.registers.get(key) ?? document.empty()
}

## Return the list sequence for one property key, or an empty list if absent.
export pure list(state: State, key: Str) -> document.ListDocument {
  state.lists.get(key) ?? document.empty_list()
}

## Return visible list string values for one key in deterministic order.
export pure list_values(state: State, key: Str) -> List[Str] {
  document.list_values(list(state, key))
}

pure list_object_key(id: document.Id) -> Str {
  f"{id.actor}:{id.counter}"
}

## Decode and apply one change into keyed map state. Dependencies must already
## be imported, actor sequences must be contiguous, duplicates are ignored and
## forks of an actor sequence are rejected.
export pure import_change(state: State, data: Bytes) -> Result[State, Error] {
  let decoded = decode(data)?
  return Ok(state) when state.changes.get(decoded.hash) is Ok(_)

  return Err(error.failure("invalid actor sequence")) when decoded.seq <= 0
  let actor_key = f"{decoded.actor}"
  let seq_key = f"{decoded.actor}:{decoded.seq}"
  return Err(error.failure("forked actor sequence")) when state.actor_seqs.get(seq_key) is Ok(_)
  for dependency in decoded.dependencies {
    if state.changes.get(dependency) is Err(_) {
      return Err(error.failure("missing dependency"))
    }
  }

  let latest = state.actor_latest.get(actor_key) ?? 0
  return Err(error.failure("invalid actor sequence")) when decoded.seq != latest + 1
  if decoded.seq > 1 {
    let previous_key = f"{decoded.actor}:{decoded.seq - 1}"
    var previous = ""
    if let Ok(hash) = state.actor_seqs.get(previous_key) {
      previous = hash
    }

    return Err(error.failure("broken actor sequence")) when previous == ""
    return Err(error.failure("broken actor sequence")) unless depends_on(previous, decoded.dependencies, state.changes)
  }

  var resolved_key = ""
  var registers = state.registers
  var lists = state.lists
  var list_objects = state.list_objects
  var list_inserts = state.list_inserts
  match decoded.operation {
    MakeList(edit) => {
      resolved_key = edit.key
      fail "list key conflict" when state.registers.get(edit.key) is Ok(_) or state.lists.get(edit.key) is Ok(_)
      let object_key = list_object_key(edit.object)
      fail "duplicate list object" when list_objects.get(object_key) is Ok(_) or list_inserts.get(object_key) is Ok(_)
      lists = state.lists.set(edit.key, document.empty_list())
      list_objects = state.list_objects.set(object_key, decoded.hash)
    }
    InsertValues(edit) => {
      let object_key = list_object_key(edit.object)
      let creation = state.list_objects.get(object_key)?
      fail "unrelated list object" unless depends_on(creation, decoded.dependencies, state.changes)
      let key = state.changes.get(creation)?.key
      resolved_key = key
      var doc = state.lists.get(key) ?? document.empty_list()
      for insert in edit.inserts {
        if let parent = insert.after {
          let origin = list_inserts.get(list_object_key(parent))?
          if origin != decoded.hash and ! depends_on(origin, decoded.dependencies, state.changes) {
            fail "unrelated list parent"
          }
        }

        let id = f"{insert.actor}:{insert.counter}"
        fail "duplicate list operation" when list_inserts.get(id) is Ok(_) or list_objects.get(id) is Ok(_)
        doc = document.list_apply(doc, insert)?
        list_inserts = list_inserts.set(id, decoded.hash)
      }

      lists = state.lists.set(key, doc)
    }
    SetValues(edit) => {
      resolved_key = edit.key
      fail "list key conflict" when state.lists.get(edit.key) is Ok(_)
      var doc = state.registers.get(edit.key) ?? document.empty()
      for write in edit.writes {
        doc = document.apply(doc, write)?
      }

      registers = state.registers.set(edit.key, doc)
    }
  }

  let record = ChangeRecord(
    key: resolved_key,
    actor: decoded.actor,
    seq: decoded.seq,
    dependencies: decoded.dependencies,
  )
  Ok({
    registers: registers,
    changes: state.changes.set(decoded.hash, record),
    actor_seqs: state.actor_seqs.set(seq_key, decoded.hash),
    actor_latest: state.actor_latest.set(actor_key, decoded.seq),
    lists: lists,
    list_objects: list_objects,
    list_inserts: list_inserts,
  })
}

## Decode and apply a dependency-ordered list of changes into keyed map state.
export pure import_changes(state: State, changes: List[Bytes]) -> Result[State, Error] {
  var next = state
  for data in changes {
    next = import_change(next, data)?
  }

  Ok(next)
}
