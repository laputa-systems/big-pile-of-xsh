##! Bounded Automerge binary change import and export for root string registers
##! and root lists of strings. A change either writes scalar strings to one
##! root map key, creates a list at one root key, or inserts, updates and
##! deletes elements of one such list. Other objects and value types, counters, marks,
##! compressed columns and trailing extra bytes return an error. Import checks
##! actor sequences, dependency hashes and causal references, ignores repeated
##! changes and rejects forks.
use document

const MAX_CHANGE_BYTES = 1048576
const MAX_OPERATIONS = 256
const MAX_DEPENDENCIES = 1024
const MAX_ACTORS = 256
const MAX_COLUMNS = 32
const MAX_STRING_BYTES = 4096
const MAX_PREDECESSORS = 16
const MAX_DELIVERY = 4096

const HEX = rx"\A(?:[0-9a-f]{8})+\z"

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

## Insertions, updates and deletions in one previously created list. Each list
## is in operation order, and together their counters are contiguous.
export type ListEdits = {object: document.Id, inserts: List[document.ListInsert], edits: List[document.ListEdit] = []}

## One step of a local list edit. Indexes count the elements visible at that
## step. Values go before the element at the index, or at the end when the
## index is the list's length. A deletion takes an index and a count.
export enum ListAction {
    Insert(Int, List[Str]),
    Update(Int, Str),
    Delete(Int, Int),
}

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
  start_op: Int,
  op_count: Int,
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

## Input for encoding any supported operation as one change. Dependencies are
## distinct 32-byte SHA-256 digests in lowercase hex, in ascending order.
export type OperationSpec = {
  actor: Int,
  seq: Int,
  timestamp: Int,
  dependencies: List[Str],
  operation: Operation,
}

## Verified metadata retained for one imported change. Its operations have the
## counters from `start_op` to `start_op + op_count - 1`.
export type ChangeRecord = {
  key: Str,
  actor: Int,
  seq: Int,
  start_op: Int,
  op_count: Int,
  dependencies: List[Str],
}

## Import state: independent scalar registers per map key, independent list
## sequences per list key, imported change records by full hash, actor sequence
## to change hash mapping, latest sequence per actor, originating changes for
## list objects, insertions and edits, and the sorted hashes no other change names as
## a dependency.
export type State = {
  registers: Map[document.Document],
  changes: Map[ChangeRecord],
  actor_seqs: Map[Str],
  actor_latest: Map[Int],
  lists: Map[document.ListDocument],
  list_objects: Map[Str],
  list_inserts: Map[Str],
  list_edits: Map[Str],
  heads: List[Str],
}

## A new local change and the state after it.
export type LocalChange = {state: State, change: Bytes}

## The result of an unordered delivery. `pending` holds the changes that still
## lack a dependency.
export type Delivery = {state: State, pending: List[Bytes]}

# One list operation as the columns hold it. `element` is the element before an
# insertion, null for the head, or the element an edit changes.
type Row = {
  element: document.Id?,
  insert: Bool,
  value: Str?,
  predecessors: List[document.Id],
}

type Sealed = {chunk: Bytes, decoded: Decoded}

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

pure decode_uint_runs(column: Bytes, max_values: Int) -> Result[List[Int?], Error] {
  let values = decode_rle_uint(column, max_values)?
  check_runs(column, values, false)
  Ok(values)
}

pure decode_uint_column(column: Bytes?, row_count: Int) -> Result[List[Int?], Error] {
  guard column != null else {
    return Ok(null_ints(row_count))
  }

  let values = decode_uint_runs(column, row_count)?
  return Err(error.failure("column row count mismatch")) when values.len() != row_count
  Ok(values)
}

pure decode_delta_column(column: Bytes?, row_count: Int) -> Result[List[Int?], Error] {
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

# A change names one key, so its key column is one run or a single value.
pure decode_key_column(column: Bytes?, row_count: Int) -> Result[List[Str?], Error] {
  guard column != null else {
    return Ok(null_strings(row_count))
  }

  let values = decode_rle_string(column, row_count)?
  return Err(error.failure("column row count mismatch")) when values.len() != row_count
  guard let key = values[0] else {
    return Err(error.failure("invalid key columns"))
  }
  return Err(error.failure("unsupported multiple keys")) when values |> any . != key
  return Err(error.failure("column encoding is not canonical")) when column != encode_key_column(key, row_count)?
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
  return Err(error.failure("invalid start op")) when start_op.value <= 0 or start_op.value > document.MAX_COUNTER
  let timestamp = read_sleb(body, pos)?
  pos = timestamp.next
  let message = read_length_bytes(body, pos, MAX_CHANGE_BYTES)?
  pos = message.next
  return Err(error.failure("invalid UTF-8 message")) when message.value.utf8() is Err(_)
  let other_count = read_uleb(body, pos)?
  pos = other_count.next
  return Err(error.failure("actor limit exceeded")) when other_count.value > MAX_ACTORS
  var oi = 0
  var last_other = -1
  let others = collect {
    while oi < other_count.value {
      let other = read_single_actor(body, pos)?
      # Automerge lists the other actors once each, in ascending order.
      return Err(error.failure("invalid actor table")) when other.value <= last_other or other.value == author
      last_other = other.value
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
      return Err(error.failure("unsupported mark")) when spec.value == COL_EXPAND or spec.value == COL_MARK_NAME
      return Err(error.failure("invalid change columns")) when spec.value <= previous or ! known_column(spec.value)
      return Err(error.failure("empty change column")) when length_read.value == 0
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
  let actions = decode_uint_runs(action_column, MAX_OPERATIONS)?
  return Err(error.failure("change has no operations")) when actions.is_empty()
  let op_count = actions.len()
  return Err(error.failure("operation counter limit exceeded")) when op_count - 1 > document.MAX_COUNTER - start_op.value
  var has_make_list = false
  var has_set = false
  var has_delete = false
  for action in actions {
    guard let value = action else {
      return Err(error.failure("unexpected null action"))
    }
    if value == 2 {
      has_make_list = true
    } else if value == 1 {
      has_set = true
    } else if value == 3 {
      has_delete = true
    } else {
      return Err(error.failure("unsupported operation action"))
    }
  }

  return Err(error.failure("unsupported mixed operations")) when has_make_list and (has_set or has_delete)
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
  let key_strings = decode_key_column(find_column(columns, COL_KEY_STRING), op_count)?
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
    return Err(error.failure("unsupported list operation")) when has_prop_key or root_objects != 0
    return Err(error.failure("unsupported list operation")) when chosen_object == null
    for index in range(op_count) {
      if insert_flags[index] {
        return Err(error.failure("invalid list insertion")) when actions[index] != 1
      } else {
        return Err(error.failure("invalid list element")) when seq_keys[index] == null
      }
    }
  } else {
    return Err(error.failure("unsupported map deletion")) when has_delete
    return Err(error.failure("unsupported list insert")) when has_insert_flag
    return Err(error.failure("unsupported non-root object")) when child_objects != 0
    return Err(error.failure("unsupported key")) when ! has_prop_key
  }

  let value_meta_column = find_column(columns, COL_VALUE_META)
  return Err(error.failure("missing value metadata column")) when value_meta_column == null
  let metas = decode_uint_runs(value_meta_column, op_count)?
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
      } else if actions[index] == 3 {
        return Err(error.failure("invalid deletion value metadata")) when meta != 0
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
  let predecessor_counts_opt = decode_uint_runs(predecessor_count_column, op_count)?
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

  return Err(error.failure("unsupported list predecessor")) when has_make_list and total_predecessors != 0
  for index in range(op_count) {
    return Err(error.failure("unsupported list predecessor")) when insert_flags[index] and predecessor_counts[index] != 0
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
    return Err(error.failure("unexpected predecessor columns")) when predecessor_actor_column != null or predecessor_counter_column != null
  }

  var used_actors: Map[Int, Int] = {}
  if let object = chosen_object {
    used_actors[object.actor] = 1
  }

  for element in seq_keys {
    if let id = element {
      used_actors[id.actor] = 1
    }
  }

  var predecessors_by_op = []
  var cursor = 0
  i = 0
  while i < op_count {
    let count = predecessor_counts[i]
    let predecessors: List[document.Id] = collect {
      var j = 0
      var last = -1
      while j < count {
        guard let actor_index = predecessor_actors[cursor] else {
          return Err(error.failure("unexpected null predecessor"))
        }
        guard let counter = predecessor_counters[cursor] else {
          return Err(error.failure("unexpected null predecessor"))
        }
        let actor = resolve_actor(actor_index, author, others)?
        return Err(error.failure("invalid predecessor counter")) when counter <= 0 or counter > document.MAX_COUNTER
        let order = counter * 256 + actor
        return Err(error.failure("unsupported predecessor order")) when order <= last
        last = order
        used_actors[actor] = 1
        yield document.Id(actor:, counter:)
        cursor = cursor + 1
        j = j + 1
      }
    }
    predecessors_by_op += [predecessors]
    i = i + 1
  }

  return Err(error.failure("predecessor column length mismatch")) when cursor != total_predecessors
  return Err(error.failure("unused actor")) unless others |> all { |other| other in used_actors }
  if has_make_list {
    let list_object = document.Id(actor: author, counter: start_op.value)
    return Ok(
      Decoded(
        operation: MakeList(ListCreation(key: chosen_key, object: list_object)),
        hash: digest,
        actor: author,
        seq: sequence.value,
        start_op: start_op.value,
        op_count:,
        dependencies: dependency_hashes,
      ),
    )
  } else if has_seq_key {
    guard let target = chosen_object else {
      return Err(error.failure("invalid list object"))
    }
    let list_inserts: List[document.ListInsert] = collect {
      for index in range(op_count) {
        let counter = add_checked(start_op.value, index)?
        if insert_flags[index] {
          yield document.ListInsert(actor: author, counter:, after: seq_keys[index], value: values[index])
        }
      }
    }
    let list_edits: List[document.ListEdit] = collect {
      for index in range(op_count) {
        let counter = add_checked(start_op.value, index)?
        let value: Str? = if actions[index] == 3 { null } else { values[index] }
        if ! insert_flags[index] {
          guard let element = seq_keys[index] else {
            return Err(error.failure("invalid list element"))
          }
          yield document.ListEdit(
            actor: author,
            counter:,
            element:,
            value:,
            predecessors: predecessors_by_op[index],
          )
        }
      }
    }
    return Ok(
      Decoded(
        operation: InsertValues(ListEdits(object: target, inserts: list_inserts, edits: list_edits)),
        hash: digest,
        actor: author,
        seq: sequence.value,
        start_op: start_op.value,
        op_count:,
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
      start_op: start_op.value,
      op_count:,
      dependencies: dependency_hashes,
    ),
  )
}

# Read lowercase hex of whole four-byte words, which is all this format needs.
pure hex_bytes(text: Str, byte_count: Int) -> Result[Bytes, Error] {
  return Err(error.failure("invalid hex length")) when text.byte_len() != byte_count * 2
  return Err(error.failure("invalid hex digit")) unless HEX.matches(text)
  let words = collect {
    for word in range(byte_count / 4) {
      yield bytes.pack_be(f"0x{text.byte_slice(word * 8, 8)}" as Int, 4)?
    }
  }
  Ok(bytes.concat(words))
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

pure encode_rle(values: List[Int?], signed_values: Bool) -> Result[Bytes, Error] {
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

pure encode_delta(values: List[Int?]) -> Result[Bytes, Error] {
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

pure check_header(actor: Int, seq: Int, dependencies: List[Str]) -> Result[Unit, Error] {
  return Err(error.failure("invalid actor id")) when actor < 0 or actor > 255
  return Err(error.failure("invalid actor sequence")) when seq <= 0
  return Err(error.failure("missing actor history")) when seq > 1 and dependencies.is_empty()
  return Err(error.failure("dependency limit exceeded")) when dependencies.len() > MAX_DEPENDENCIES
  var previous = ""
  for dependency in dependencies {
    return Err(error.failure("unsorted dependencies")) when dependency <= previous
    previous = dependency
  }

  Ok(())
}

pure check_counters(start_op: Int, op_count: Int) -> Result[Unit, Error] {
  return Err(error.failure("change has no operations")) when op_count <= 0
  return Err(error.failure("operation limit exceeded")) when op_count > MAX_OPERATIONS
  return Err(error.failure("invalid operation counter")) when start_op <= 0 or start_op > document.MAX_COUNTER
  return Err(error.failure("operation counter limit exceeded")) when op_count - 1 > document.MAX_COUNTER - start_op
  Ok(())
}

# Frame checked columns as a change chunk and read it back through `decode`.
pure seal(
  actor: Int,
  seq: Int,
  timestamp: Int,
  dependencies: List[Str],
  start_op: Int,
  others: List[Int],
  columns: List[Column],
) -> Result[Sealed, Error] {
  let dependency_parts = [hex_bytes(dependency, 32)? for dependency in dependencies]
  let other_parts = [bytes.from_ints([1, other])? for other in others]
  var body_parts: List[Bytes] = [
    encode_uleb(dependencies.len())?,
    @dependency_parts,
    bytes.from_ints([1, actor])?,
    encode_uleb(seq)?,
    encode_uleb(start_op)?,
    encode_sleb(timestamp)?,
    encode_uleb(0)?,
    encode_uleb(others.len())?,
    @other_parts,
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
  Ok({chunk: chunk, decoded: decode(chunk)?})
}

## Encode one uncompressed single-actor root map scalar string change. Supports
## one property key, one or more scalar string puts with contiguous counters
## starting at the first write counter, no other actors, no message, empty or
## 32-byte lowercase hex dependency digests and same-actor predecessors sorted
## by ascending counter. Unsupported or unbounded inputs return an error and
## the result is validated through the shared decoder. Later changes require
## dependencies. Only import can verify continuity against actual history.
export pure encode(spec: ChangeSpec) -> Result[Bytes, Error] {
  Ok(seal_writes(spec)?.chunk)
}

pure seal_writes(spec: ChangeSpec) -> Result[Sealed, Error] {
  check_header(spec.actor, spec.seq, spec.dependencies)
  let edits = spec.edits
  return Err(error.failure("key limit exceeded")) when edits.key.byte_len() > MAX_STRING_BYTES
  return Err(error.failure("change has no operations")) when edits.writes.is_empty()
  let start_op = edits.writes[0].counter
  check_counters(start_op, edits.writes.len())
  let metas: List[Int?] = collect {
    for write in edits.writes {
      yield write.value.byte_len() * 16 + 6
    }
  }
  let actions: List[Int?] = collect {
    for _ in edits.writes {
      yield 1
    }
  }
  var value_parts = []
  var predecessor_counts: List[Int?] = []
  var predecessor_actors: List[Int?] = []
  var predecessor_deltas: List[Int?] = []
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

  seal(spec.actor, spec.seq, spec.timestamp, spec.dependencies, start_op, [], columns)
}

pure seal_creation(spec: OperationSpec, creation: ListCreation) -> Result[Sealed, Error] {
  let {key, object} = creation
  return Err(error.failure("key limit exceeded")) when key.byte_len() > MAX_STRING_BYTES
  return Err(error.failure("unsupported multiple actors")) when object.actor != spec.actor
  check_counters(object.counter, 1)
  let columns = [
    Column(COL_KEY_STRING, encode_key_column(key, 1)?),
    Column(COL_INSERT, encode_uleb(1)?),
    Column(COL_ACTION, encode_rle([2], false)?),
    Column(COL_VALUE_META, encode_rle([0], false)?),
    Column(COL_PRED_COUNT, encode_rle([0], false)?),
  ]
  seal(spec.actor, spec.seq, spec.timestamp, spec.dependencies, object.counter, [], columns)
}

pure check_reference(id: document.Id) -> Result[Unit, Error] {
  return Err(error.failure("invalid list reference")) when id.actor < 0 or id.actor > 255
  return Err(error.failure("invalid list reference")) when id.counter <= 0 or id.counter > document.MAX_COUNTER
  Ok(())
}

# Put insertions and edits back into operation order, checking each of them
# against the change that makes it.
pure list_rows(actor: Int, edits: ListEdits) -> Result[List[Row], Error] {
  let {object, inserts, edits: changes} = edits
  let count = inserts.len() + changes.len()
  return Err(error.failure("change has no operations")) when count == 0
  var next_insert = 0
  var next_edit = 0
  var expected = 0
  let rows: List[Row] = collect {
    for _ in range(count) {
      let inserting = next_insert < inserts.len()
        and (next_edit >= changes.len() or inserts[next_insert].counter <= changes[next_edit].counter)
      let {author, counter, row} = if inserting {
        let item = inserts[next_insert]
        next_insert += 1
        {
          author: item.actor,
          counter: item.counter,
          row: Row(element: item.after, insert: true, value: item.value, predecessors: []),
        }
      } else {
        let item = changes[next_edit]
        next_edit += 1
        {
          author: item.actor,
          counter: item.counter,
          row: Row(element: item.element, insert: false, value: item.value, predecessors: item.predecessors),
        }
      }
      if expected == 0 {
        check_counters(counter, count)
        return Err(error.failure("invalid list object")) when object.counter >= counter
        expected = counter
      }

      return Err(error.failure("unsupported multiple actors")) when author != actor
      return Err(error.failure("non-contiguous operation counters")) when counter != expected
      expected += 1
      if let value = row.value {
        return Err(error.failure("write limit exceeded")) when value.byte_len() > MAX_STRING_BYTES
      }

      if let element = row.element {
        check_reference(element)
        # An element is newer than its list and older than what refers to it.
        return Err(error.failure("invalid list element")) when element.counter <= object.counter
        return Err(error.failure("invalid list element")) when element.counter >= counter
      }

      return Err(error.failure("missing predecessor")) when ! row.insert and row.predecessors.is_empty()
      return Err(error.failure("predecessor limit exceeded")) when row.predecessors.len() > MAX_PREDECESSORS
      var previous = -1
      for predecessor in row.predecessors {
        check_reference(predecessor)
        return Err(error.failure("invalid predecessor")) when predecessor.counter >= counter
        let order = predecessor.counter * 256 + predecessor.actor
        return Err(error.failure("unsupported predecessor order")) when order <= previous
        previous = order
      }

      yield row
    }
  }
  Ok(rows)
}

pure seal_list_edits(spec: OperationSpec, edits: ListEdits) -> Result[Sealed, Error] {
  let {object, inserts, edits: changes} = edits
  check_reference(object)
  let rows = list_rows(spec.actor, edits)?
  let start_op = if inserts.is_empty() {
    changes[0].counter
  } else if changes.is_empty() or inserts[0].counter < changes[0].counter {
    inserts[0].counter
  } else {
    changes[0].counter
  }
  let predecessors = [
    predecessor
    for row in rows
    for predecessor in row.predecessors
  ]
  var used: Map[Int, Int] = {[object.actor]: 1}
  for row in rows {
    if let element = row.element {
      used[element.actor] = 1
    }
  }

  for predecessor in predecessors {
    used[predecessor.actor] = 1
  }

  # The author is actor 0 and the others follow in ascending order.
  let others = [actor for {key: actor} in used if actor != spec.actor]
  var indexes: Map[Int, Int] = {[spec.actor]: 0}
  for other in others {
    indexes[other] = indexes.len()
  }

  let object_index = indexes.get(object.actor)?
  var key_actors: List[Int?] = []
  var key_counters: List[Int?] = []
  var metas: List[Int?] = []
  var value_parts = []
  # Alternating run lengths, starting with operations that do not insert.
  var insert_runs = [0]
  var inserting = false
  for row in rows {
    if let element = row.element {
      key_actors += [indexes.get(element.actor)?]
      key_counters += [element.counter]
    } else {
      key_actors += [null]
      key_counters += [0]
    }

    if let value = row.value {
      let raw = bytes.from_text(value)
      metas += [raw.len() * 16 + 6]
      value_parts += [raw]
    } else {
      metas += [0]
    }

    if row.insert != inserting {
      inserting = row.insert
      insert_runs += [0]
    }

    insert_runs[insert_runs.len() - 1] += 1
  }

  let actions: List[Int?] = [if row.value == null { 3 } else { 1 } for row in rows]
  let predecessor_counts: List[Int?] = [row.predecessors.len() for row in rows]
  let predecessor_actors: List[Int?] = [indexes.get(predecessor.actor)? for predecessor in predecessors]
  let predecessor_counters: List[Int?] = [predecessor.counter for predecessor in predecessors]
  let raw_values = bytes.concat(value_parts)
  # A column without values, or of nulls only, is left out.
  let columns: List[Column] = collect {
    yield Column(COL_OBJ_ACTOR, encode_rle([object_index for _ in rows], false)?)
    yield Column(COL_OBJ_COUNTER, encode_rle([object.counter for _ in rows], false)?)
    yield Column(COL_KEY_ACTOR, encode_rle(key_actors, false)?) when key_actors |> any . != null
    yield Column(COL_KEY_COUNTER, encode_delta(key_counters)?)
    yield Column(COL_INSERT, bytes.concat([encode_uleb(length)? for length in insert_runs]))
    yield Column(COL_ACTION, encode_rle(actions, false)?)
    yield Column(COL_VALUE_META, encode_rle(metas, false)?)
    yield Column(COL_VALUE, raw_values) unless raw_values.is_empty()
    yield Column(COL_PRED_COUNT, encode_rle(predecessor_counts, false)?)
    if ! predecessors.is_empty() {
      yield Column(COL_PRED_ACTOR, encode_rle(predecessor_actors, false)?)
      yield Column(COL_PRED_COUNTER, encode_delta(predecessor_counters)?)
    }
  }
  seal(spec.actor, spec.seq, spec.timestamp, spec.dependencies, start_op, others, columns)
}

pure seal_operation(spec: OperationSpec) -> Result[Sealed, Error] {
  check_header(spec.actor, spec.seq, spec.dependencies)
  match spec.operation {
    SetValues(edits) => seal_writes(
      ChangeSpec(
        actor: spec.actor,
        seq: spec.seq,
        timestamp: spec.timestamp,
        dependencies: spec.dependencies,
        edits:,
      ),
    )
    MakeList(creation) => seal_creation(spec, creation)
    InsertValues(edits) => seal_list_edits(spec, edits)
  }
}

## Encode one uncompressed change for any supported operation. Operation
## counters must be contiguous and owned by the change's actor, and list
## references must be older than the operations that use them. Only import can
## check references and dependencies against an actual history; `create_list`
## and `edit_list` derive all of them from a state.
export pure encode_operation(spec: OperationSpec) -> Result[Bytes, Error] {
  Ok(seal_operation(spec)?.chunk)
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

# Whether every change in `targets` is among `start` or their ancestors.
pure all_reachable(targets: List[Str], start: List[Str], state: State) -> Bool {
  var wanted: Map[Int] = {}
  for target in targets {
    wanted[target] = 1 when target not in start
  }

  return true when wanted.is_empty()
  # A change that builds on every head has the whole state as its history.
  return true when state.heads |> all { |head| head in start }
  var missing = wanted.len()
  var pending = start
  var seen: Map[Int] = {}
  var cursor = 0
  while cursor < pending.len() {
    let current = pending[cursor]
    cursor = cursor + 1
    continue when current in seen
    seen[current] = 1
    if current in wanted {
      missing = missing - 1
      return true when missing == 0
    }

    if let Ok(record) = state.changes.get(current) {
      pending += record.dependencies
    }
  }

  false
}

## Create an empty keyed import state.
export pure empty() -> State {
  {
    registers: {},
    changes: {},
    actor_seqs: {},
    actor_latest: {},
    lists: {},
    list_objects: {},
    list_inserts: {},
    list_edits: {},
    heads: [],
  }
}

## Return the sorted hashes of the changes that no imported change depends on.
export pure heads(state: State) -> List[Str] {
  state.heads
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

pure op_key(id: document.Id) -> Str {
  f"{id.actor}:{id.counter}"
}

pure last_op(record: ChangeRecord) -> Int {
  record.start_op + record.op_count - 1
}

pure invalid_state(reason: Str) -> Result[Int, Error] {
  Err(error.failure(f"invalid state: {reason}"))
}

# Check that the parts of a state agree and return its highest operation counter.
pure check_state(state: State) -> Result[Int, Error] {
  var highest = 0
  # Every operation by its key, with the change that made it.
  var owners: Map[Str] = {}
  var named: Map[Int] = {}
  var latest: Map[Int] = {}
  for {key: hash, value: record} in state.changes {
    let {actor, seq, start_op, op_count, dependencies} = record
    let _ = hex_bytes(hash, 32)?
    check_header(actor, seq, dependencies |> sort)
    check_counters(start_op, op_count)
    return invalid_state("actor sequence") when (state.actor_seqs.get(f"{actor}:{seq}") ?? "") != hash
    return invalid_state("broken actor sequence") when seq > 1 and f"{actor}:{seq - 1}" not in state.actor_seqs
    latest[f"{actor}"] = seq when seq > (latest.get(f"{actor}") ?? 0)
    for dependency in dependencies {
      named[dependency] = 1
      if let Ok(earlier) = state.changes.get(dependency) {
        return invalid_state("operation order") when last_op(earlier) >= start_op
      } else {
        return invalid_state("missing dependency")
      }
    }

    for counter in range(start_op, start_op + op_count) {
      let id = f"{actor}:{counter}"
      return invalid_state("duplicate operation id") when id in owners
      owners[id] = hash
    }

    highest = last_op(record) when last_op(record) > highest
  }

  return invalid_state("actor sequence") when state.actor_seqs.len() != state.changes.len()
  return invalid_state("actor sequence") when latest != state.actor_latest
  return invalid_state("heads") when state.heads != [hash for {key: hash} in state.changes if hash not in named]

  var used = 0
  for {key, value: doc} in state.registers {
    let _ = document.apply_all(doc, [])?
    return invalid_state("list key conflict") when key in state.lists
    for write in doc.writes {
      guard let owner = owners.get(f"{write.actor}:{write.counter}") else {
        return invalid_state("unowned write")
      }
      return invalid_state("unowned write") when state.changes.get(owner)?.key != key
    }

    used = used + doc.writes.len()
  }

  return invalid_state("list objects") when state.list_objects.len() != state.lists.len()
  var created: Map[Int] = {}
  for {key: id, value: hash} in state.list_objects {
    return invalid_state("list objects") when (owners.get(id) ?? "") != hash
    let key = state.changes.get(hash)?.key
    return invalid_state("list objects") when key not in state.lists or key in created
    created[key] = 1
  }

  used = used + state.list_objects.len()
  var inserts = 0
  var edits = 0
  for {key, value: doc} in state.lists {
    let _ = document.list_apply_all(doc, [])?
    for edit in doc.edits {
      let id = f"{edit.actor}:{edit.counter}"
      guard let owner = owners.get(id) else {
        return invalid_state("list edits")
      }
      return invalid_state("list edits") when (state.list_edits.get(id) ?? "") != owner
      return invalid_state("list edits") when state.changes.get(owner)?.key != key
    }

    edits = edits + doc.edits.len()
    for insert in doc.inserts {
      let id = f"{insert.actor}:{insert.counter}"
      guard let owner = owners.get(id) else {
        return invalid_state("list inserts")
      }
      return invalid_state("list inserts") when (state.list_inserts.get(id) ?? "") != owner
      return invalid_state("list inserts") when state.changes.get(owner)?.key != key
    }

    inserts = inserts + doc.inserts.len()
  }

  return invalid_state("list inserts") when inserts != state.list_inserts.len()
  return invalid_state("list edits") when edits != state.list_edits.len()
  return invalid_state("unused operation") when used + inserts + edits != owners.len()
  Ok(highest)
}

## Check a state that may not come from this module's import functions. Its
## records, sequences, dependencies, heads, registers and lists must describe
## the same operations. Change hashes cannot be checked without the changes.
export pure validate(state: State) -> Result[State, Error] {
  let _ = check_state(state)?
  Ok(state)
}

# The change that made an operation. The counters of an actor's changes ascend
# with their sequence numbers.
pure find_origin(state: State, id: document.Id) -> Result[Str, Error] {
  var low = 1
  var high = state.actor_latest.get(f"{id.actor}") ?? 0
  while low <= high {
    let seq = (low + high) / 2
    let hash = state.actor_seqs.get(f"{id.actor}:{seq}")?
    let record = state.changes.get(hash)?
    if id.counter < record.start_op {
      high = seq - 1
    } else if id.counter > last_op(record) {
      low = seq + 1
    } else {
      return Ok(hash)
    }
  }

  Err(error.failure("missing predecessor"))
}

pure import_decoded(state: State, decoded: Decoded) -> Result[State, Error] {
  return Ok(state) when decoded.hash in state.changes

  check_header(decoded.actor, decoded.seq, decoded.dependencies |> sort)
  let actor_key = f"{decoded.actor}"
  let seq_key = f"{decoded.actor}:{decoded.seq}"
  return Err(error.failure("forked actor sequence")) when seq_key in state.actor_seqs
  for dependency in decoded.dependencies {
    if let Ok(record) = state.changes.get(dependency) {
      return Err(error.failure("operation counter behind history")) when last_op(record) >= decoded.start_op
    } else {
      return Err(error.failure("missing dependency"))
    }
  }

  let latest = state.actor_latest.get(actor_key) ?? 0
  return Err(error.failure("invalid actor sequence")) when decoded.seq != latest + 1
  if decoded.seq > 1 {
    let previous = state.actor_seqs.get(f"{decoded.actor}:{decoded.seq - 1}")?
    return Err(error.failure("broken actor sequence")) unless all_reachable([previous], decoded.dependencies, state)
  }

  var resolved_key = ""
  var registers = state.registers
  var lists = state.lists
  var list_objects = state.list_objects
  var list_inserts = state.list_inserts
  var list_edits = state.list_edits
  match decoded.operation {
    MakeList(edit) => {
      resolved_key = edit.key
      fail "list key conflict" when edit.key in state.registers or edit.key in state.lists
      let object_key = op_key(edit.object)
      fail "duplicate list object" when object_key in list_objects or object_key in list_inserts or object_key in list_edits
      lists[edit.key] = document.empty_list()
      list_objects[object_key] = decoded.hash
    }
    InsertValues(edit) => {
      let creation = state.list_objects.get(op_key(edit.object))?
      fail "unrelated list object" unless all_reachable([creation], decoded.dependencies, state)
      let key = state.changes.get(creation)?.key
      resolved_key = key
      var origins: Map[Int] = {}
      for insert in edit.inserts {
        if let parent = insert.after {
          let origin = list_inserts.get(op_key(parent))?
          origins[origin] = 1 when origin != decoded.hash
        }

        let id = f"{insert.actor}:{insert.counter}"
        fail "duplicate list operation" when id in list_inserts or id in list_objects or id in list_edits
        list_inserts[id] = decoded.hash
      }

      for item in edit.edits {
        for reference in [item.element, @item.predecessors] {
          let named = op_key(reference)
          let origin = if named in list_inserts { list_inserts.get(named)? } else { list_edits.get(named)? }
          origins[origin] = 1 when origin != decoded.hash
        }

        let id = f"{item.actor}:{item.counter}"
        fail "duplicate list operation" when id in list_inserts or id in list_objects or id in list_edits
        list_edits[id] = decoded.hash
      }

      fail "unrelated list reference" unless all_reachable(origins.keys(), decoded.dependencies, state)
      lists[key] = document.list_apply_all(state.lists.get(key)?, edit.inserts, edit.edits)?
    }
    SetValues(edit) => {
      resolved_key = edit.key
      fail "list key conflict" when edit.key in state.lists
      var origins: Map[Int] = {}
      for write in edit.writes {
        for predecessor in write.predecessors {
          continue when predecessor.actor == decoded.actor and predecessor.counter >= decoded.start_op
          origins[find_origin(state, predecessor)?] = 1
        }
      }

      fail "unrelated predecessor" unless all_reachable(origins.keys(), decoded.dependencies, state)
      registers[edit.key] = document.apply_all(state.registers.get(edit.key) ?? document.empty(), edit.writes)?
    }
  }

  let record = ChangeRecord(
    key: resolved_key,
    actor: decoded.actor,
    seq: decoded.seq,
    start_op: decoded.start_op,
    op_count: decoded.op_count,
    dependencies: decoded.dependencies,
  )
  let remaining = [head for head in state.heads if head not in decoded.dependencies]
  Ok({
    registers: registers,
    changes: state.changes.set(decoded.hash, record),
    actor_seqs: state.actor_seqs.set(seq_key, decoded.hash),
    actor_latest: state.actor_latest.set(actor_key, decoded.seq),
    lists: lists,
    list_objects: list_objects,
    list_inserts: list_inserts,
    list_edits: list_edits,
    heads: [@remaining, decoded.hash] |> sort,
  })
}

## Decode and apply one change into keyed map state. Dependencies must already
## be imported, actor sequences must be contiguous, duplicates are ignored and
## forks of an actor sequence are rejected. The state is checked first, which
## takes time in proportion to its size.
export pure import_change(state: State, data: Bytes) -> Result[State, Error] {
  import_changes(state, [data])
}

## Decode and apply a dependency-ordered list of changes into keyed map state,
## checking the given state once.
export pure import_changes(state: State, changes: List[Bytes]) -> Result[State, Error] {
  let _ = check_state(state)?
  var next = state
  for data in changes {
    next = import_decoded(next, decode(data)?)?
  }

  Ok(next)
}

## Apply changes that arrive in any order and any number of times. Changes
## whose dependencies are absent come back as `pending`, once each, to be
## delivered again with later changes. Any other problem is an error.
export pure import_unordered(state: State, changes: List[Bytes]) -> Result[Delivery, Error] {
  return Err(error.failure("delivery limit exceeded")) when changes.len() > MAX_DELIVERY
  let _ = check_state(state)?
  let decoded = [decode(data)? for data in changes]
  # How many dependencies each change still lacks, and who waits for a hash.
  var missing = [0 for _ in decoded]
  var waiting: Map[List[Int]] = {}
  var ready = []
  var delivered: Map[Int] = {}
  for i in range(decoded.len()) {
    let item = decoded[i]
    continue when item.hash in delivered or item.hash in state.changes

    delivered[item.hash] = i
    for dependency in item.dependencies {
      if dependency not in state.changes {
        missing[i] += 1
        waiting[dependency] = [@waiting.get(dependency) ?? [], i]
      }
    }

    ready += [i] when missing[i] == 0
  }

  var next = state
  var cursor = 0
  while cursor < ready.len() {
    let item = decoded[ready[cursor]]
    cursor = cursor + 1
    next = import_decoded(next, item)?
    for i in waiting.get(item.hash) ?? [] {
      missing[i] -= 1
      ready += [i] when missing[i] == 0
    }
  }

  let pending = [changes[i] for i in range(decoded.len()) if missing[i] > 0]
  Ok({state: next, pending: pending})
}

# Make the actor's next change on top of everything in the state.
pure commit(state: State, actor: Int, timestamp: Int, operation: Operation) -> Result[LocalChange, Error] {
  let seq = (state.actor_latest.get(f"{actor}") ?? 0) + 1
  let sealed = seal_operation(OperationSpec(actor:, seq:, timestamp:, dependencies: state.heads, operation:))?
  Ok({state: import_decoded(state, sealed.decoded)?, change: sealed.chunk})
}

## Create an empty list at a root key that holds nothing yet. The change
## depends on the state's heads and takes the next operation counter.
export pure create_list(state: State, actor: Int, key: Str, timestamp: Int) -> Result[LocalChange, Error] {
  let counter = check_state(state)? + 1
  return Err(error.failure("list key conflict")) when key in state.registers or key in state.lists
  commit(state, actor, timestamp, .MakeList(ListCreation(key:, object: document.Id(actor:, counter:))))
}

pure find_object(state: State, key: Str) -> Result[document.Id, Error] {
  for hash in state.list_objects.values() {
    let {actor, start_op, key: created} = state.changes.get(hash)?
    return Ok(document.Id(actor:, counter: start_op)) when created == key
  }

  Err(error.failure("missing list"))
}

# The operations behind the current values of an element.
pure written_by(values: List[document.ListValue]) -> List[document.Id] {
  [document.Id(actor: item.actor, counter: item.counter) for item in values]
}

## Make one change from a sequence of insertions, updates and deletions in one
## list. The change depends on the state's heads and takes the next operation
## counters. As in Automerge, an update to the value an element without
## conflicts already has makes no operation; a change with none is an error.
export pure edit_list(
  state: State,
  actor: Int,
  key: Str,
  actions: List[ListAction],
  timestamp: Int,
) -> Result[LocalChange, Error] {
  var counter = check_state(state)? + 1
  let object = find_object(state, key)?
  let start_op = counter
  var doc = list(state, key)
  var inserts: List[document.ListInsert] = []
  var edits: List[document.ListEdit] = []
  for action in actions {
    let present = document.list_elements(doc)
    var new_inserts: List[document.ListInsert] = []
    var new_edits: List[document.ListEdit] = []
    match action {
      Insert(index, values) => {
        fail "list index out of range" when index < 0 or index > present.len()
        fail "operation limit exceeded" when values.len() > MAX_OPERATIONS
        var after: document.Id? = null
        after = present[index - 1].id when index > 0
        for value in values {
          new_inserts += [document.ListInsert(actor:, counter:, after:, value:)]
          after = document.Id(actor:, counter:)
          counter += 1
        }
      }
      Update(index, value) => {
        fail "list index out of range" when index < 0 or index >= present.len()
        let {id: element, values} = present[index]
        if values.len() > 1 or values[0].value != value {
          let predecessors = written_by(values)
          new_edits += [document.ListEdit(actor:, counter:, element:, value:, predecessors:)]
          counter += 1
        }
      }
      Delete(index, count) => {
        fail "list index out of range" when index < 0 or count < 0 or index > present.len() or count > present.len() - index
        for {id: element, values} in present[index..index + count] {
          let predecessors = written_by(values)
          new_edits += [document.ListEdit(actor:, counter:, element:, value: null, predecessors:)]
          counter += 1
        }
      }
    }

    return Err(error.failure("operation limit exceeded")) when counter - start_op > MAX_OPERATIONS
    doc = document.list_apply_all(doc, new_inserts, new_edits)?
    inserts += new_inserts
    edits += new_edits
  }

  commit(state, actor, timestamp, .InsertValues(ListEdits(object:, inserts:, edits:)))
}

## Insert strings before the element at `index`, or at the end when `index` is
## the list's length. Each string follows the one before it, and the first
## follows the element at `index - 1`.
export pure insert_at(
  state: State,
  actor: Int,
  key: Str,
  index: Int,
  values: List[Str],
  timestamp: Int,
) -> Result[LocalChange, Error] {
  edit_list(state, actor, key, [.Insert(index, values)], timestamp)
}
