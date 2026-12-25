##! Automerge documents of nested maps, lists and text. `edit` makes a change
##! from any number of edits, `deliver` applies changes in any order, and
##! `objects`, `conflicts` and `show` read the result. A change may hold many
##! operations on several objects, written by actors with ids of any usual
##! length. Marks, tables, compressed changes and columns, trailing extra
##! bytes, unsigned values past 63 bits and NaN return an error.
use wire

const MAX_CHANGE_BYTES = 16777216
const MAX_OPERATIONS = 65536
const MAX_PREDECESSORS = 262144
const MAX_DELIVERY = 65536
const MAX_FILE_BYTES = 67108864
const MAX_ACTORS = 65535

# An operation is known by the number counter * SPAN + index of its actor.
const SPAN = 65536
# Maps by operation are split by counter, because the first store into a map
# that someone else still holds copies all of it.
const SHELF = 64
const BLOCK = 128

const LOWEST = -9223372036854775807 - 1

# What a change has seen of an actor is one number: the actor's last operation
# times TURN, plus its last sequence number, as a change may have no operation.
const TURN = 2147483648

## A value that is not an object. `Time` is in milliseconds, and `Counter`
## holds the value a counter starts with.
export enum Value {
    Nothing,
    Truth(Bool),
    Whole(Int),
    Unsigned(Int),
    Real(Float),
    Text(Str),
    Blob(Bytes),
    Time(Int),
    Counter(Int),
}

## The objects a document is built from.
export enum Kind {
    MapObject,
    ListObject,
    TextObject,
}

## What an operation does to a map key or a list element.
export enum Action {
    Set(Value),
    Make(Kind),
    Delete,
    Increment(Int),
}

## One operation of a change. It refers to others as counter * 65536 + index in
## the change's list of actors, and to the root map or the head of a list as 0.
## `key` is null in lists. `element` is the element before an insertion, or the
## one that is changed.
export type Operation = {
  object: Int,
  key: Str?,
  element: Int,
  insert: Bool,
  action: Action,
  predecessors: List[Int],
}

## A decoded change. The first actor made it. Operation counters start at
## `start_op`. `time` is in seconds.
export type Change = {
  hash: Str,
  actors: List[Str],
  seq: Int,
  start_op: Int,
  time: Int,
  message: Str,
  dependencies: List[Str],
  operations: List[Operation],
}

type Sealed = {chunk: Bytes, change: Change}

## A value or object written by one operation, and the place it was written to.
export type Item = {object: Int, key: Str?, element: Int, action: Action}

## An applied change. `reach` holds, for every actor among the authors of the
## change and its ancestors, the last operation times 2^31 plus the last sequence
## number, without trailing zeros.
export type Applied = {chunk: Bytes, dependencies: List[Str], last_op: Int, reach: List[Int]}

## A document with its history. Operations are numbered as in `Operation`, but
## by index in `actors`. `last_ops` is `reach` for the last change of each actor.
## `totals` holds counters with their increments, added modulo 2^64. `fields`
## and `values` hold the operations behind the current values of each key and
## element, and `next` links all elements in order, starting at the negated
## number of their list. `views` holds visible elements of some lists, to find
## an index in.
export type State = {
  actors: List[Str],
  indexes: Map[Int],
  seqs: List[Int],
  last_ops: List[Int],
  changes: Map[Map[Applied]],
  heads: List[Str],
  highest: Int,
  items: Map[Int, Map[Int, Item]],
  totals: Map[Int, Int],
  fields: Map[Int, Map[List[Int]]],
  values: Map[Int, Map[Int, List[Int]]],
  next: Map[Int, Map[Int, Int]],
  views: Map[Int, List[List[Int]]],
}

## A new local change and the state after it.
export type LocalChange = {state: State, change: Bytes}

## The result of a delivery. `pending` holds the changes that still lack a
## dependency.
export type Delivery = {state: State, pending: List[Bytes]}

## One step from an object to the value it shows at a key or a position.
export enum Step { Key(Str), At(Int) }

## One local edit. `Put` acts on a key or an existing element. `Insert` puts
## values and new empty objects before the position its path ends with, or at
## the end.
export enum Edit { Put(List[Step], Action), Insert(List[Step], List[Action]) }

## One of the conflicting values at a place. The last one is what Automerge
## shows. A counter includes its increments. `id` is Automerge's operation id.
export type Entry = {id: Str, action: Action}

## The contents of one object: `fields` of a map or `elements` of a sequence.
export type ObjectView = {kind: Kind, fields: Map[List[Entry]], elements: List[List[Entry]]}

type Place = {path: List[Step], inserting: Bool, actions: List[Action]}

# ---- Changes ----

pure read_value(meta: Int, data: Bytes) -> Result[Value, Error] {
  let kind = meta.bit_and(15)
  if kind == 6 {
    if let Ok(text) = data.utf8() {
      return Ok(.Text(text))
    }

    return Err(error.failure("invalid UTF-8 string value"))
  }

  return Ok(.Blob(data)) when kind == 7
  if kind <= 2 {
    return Err(error.failure("invalid value")) unless data.is_empty()
    return Ok(.Nothing) when kind == 0
    return Ok(.Truth(kind == 2))
  }

  if kind == 5 {
    return Err(error.failure("invalid float value")) when data.len() != 8
    let number = bytes.unpack_float(data, 0, "binary64", "little")?
    return Err(error.failure("unsupported NaN")) when number != number
    return Ok(.Real(number))
  }

  return Err(error.failure("unsupported value type")) when kind > 9
  let read = if kind == 3 { wire.read_uleb(data, 0)? } else { wire.read_sleb(data, 0)? }
  return Err(error.failure("invalid number value")) when read.next != data.len()
  return Ok(.Unsigned(read.value)) when kind == 3
  return Ok(.Whole(read.value)) when kind == 4
  return Ok(.Counter(read.value)) when kind == 8
  Ok(.Time(read.value))
}

type Coded = {kind: Int, data: Bytes}

pure code_value(value: Value) -> Result[Coded, Error] {
  let coded: Coded = match value {
    Text(text) => {kind: 6, data: bytes.from_text(text)},
    Whole(number) => {kind: 4, data: wire.encode_sleb(number)?},
    Nothing => {kind: 0, data: b""},
    Truth(flag) => {kind: if flag { 2 } else { 1 }, data: b""},
    Unsigned(number) => {kind: 3, data: wire.encode_uleb(number)?},
    Real(number) => {kind: 5, data: bytes.pack_float(number, "binary64", "little")?},
    Blob(data) => {kind: 7, data: data},
    Time(number) => {kind: 9, data: wire.encode_sleb(number)?},
    Counter(number) => {kind: 8, data: wire.encode_sleb(number)?},
  }
  Ok(coded)
}

# A reference to an earlier operation from its two columns.
pure reference(actor: Int?, counter: Int?, actors: Int, before: Int) -> Result[Int, Error] {
  if actor != null and counter != null {
    return Err(error.failure("invalid actor index")) when actor >= actors
    return Err(error.failure("invalid operation reference")) when counter <= 0 or counter >= before
    return Ok(counter * SPAN + actor)
  }

  Err(error.failure("invalid operation reference"))
}

# Add as Automerge does, modulo 2^64. The sum does not depend on the order in
# which increments arrive.
pure add_wrapping(a: Int, b: Int) -> Int {
  if let Ok(sum) = wire.add_checked(a, b) {
    sum
  } else {
    # Both have the same sign, and turning the top bit moves each by 2^63.
    a.word_xor(LOWEST) + b.word_xor(LOWEST)
  }
}

# Whether an operation comes after another one: by counter, then by actor.
pure newer(left: Int, right: Int, actors: List[Str]) -> Bool {
  let first = left / SPAN
  let second = right / SPAN
  first > second or (first == second and actors[left % SPAN] > actors[right % SPAN])
}

## Decode one uncompressed change without looking at any history.
export pure decode(data: Bytes) -> Result[Change, Error] {
  let {envelope, hash} = wire.open(data, MAX_CHANGE_BYTES)?
  let {columns, start_op, ..} = envelope
  let actors = [envelope.actor, @envelope.others]
  return Err(error.failure("invalid actor sequence")) when envelope.seq <= 0
  guard let action_column = wire.find_column(columns, wire.COL_ACTION) else {
    # Automerge writes a change without operations as one without columns.
    return Err(error.failure("missing action column")) unless columns.is_empty()
    return Err(error.failure("unused actor")) unless envelope.others.is_empty()
    let {seq, time, message, dependencies, ..} = envelope
    return Ok(Change(hash:, actors:, seq:, start_op:, time:, message:, dependencies:, operations: []))
  }
  let codes = wire.decode_uint_runs(action_column, MAX_OPERATIONS)?
  let count = codes.len()
  return Err(error.failure("operation counter limit exceeded")) when count - 1 > wire.MAX_COUNTER - start_op
  let object_actors = wire.decode_uint_column(wire.find_column(columns, wire.COL_OBJ_ACTOR), count)?
  let object_counters = wire.decode_uint_column(wire.find_column(columns, wire.COL_OBJ_COUNTER), count)?
  let element_actors = wire.decode_uint_column(wire.find_column(columns, wire.COL_KEY_ACTOR), count)?
  let element_counters = wire.decode_delta_column(wire.find_column(columns, wire.COL_KEY_COUNTER), count)?
  let keys = wire.decode_strings(wire.find_column(columns, wire.COL_KEY_STRING), count)?
  let flags = wire.decode_booleans(wire.find_column(columns, wire.COL_INSERT), count)?
  let metas = wire.decode_uint_column(wire.find_column(columns, wire.COL_VALUE_META), count)?
  let raw = wire.find_column(columns, wire.COL_VALUE) ?? b""
  let predecessor_counts = wire.decode_uint_column(wire.find_column(columns, wire.COL_PRED_COUNT), count)?
  var total = 0
  for amount in predecessor_counts {
    guard amount != null else {
      return Err(error.failure("invalid predecessor count"))
    }
    return Err(error.failure("predecessor limit exceeded")) when amount > MAX_PREDECESSORS - total
    total += amount
  }

  let predecessor_actor_column = wire.find_column(columns, wire.COL_PRED_ACTOR)
  let predecessor_counter_column = wire.find_column(columns, wire.COL_PRED_COUNTER)
  let named = predecessor_actor_column != null or predecessor_counter_column != null
  return Err(error.failure("unexpected predecessor columns")) when total == 0 and named
  let predecessor_actors = wire.decode_uint_column(predecessor_actor_column, total)?
  let predecessor_counters = wire.decode_delta_column(predecessor_counter_column, total)?
  var used = [false for _ in actors]
  used[0] = true
  var value_at = 0
  var cursor = 0
  let operations: List[Operation] = collect {
    for i in range(count) {
      let counter = start_op + i
      let key = keys[i]
      let insert = flags[i]
      var object = 0
      if object_actors[i] != null or object_counters[i] != null {
        object = reference(object_actors[i], object_counters[i], actors.len(), counter)?
        used[object % SPAN] = true
      }

      var element = 0
      if key != null {
        return Err(error.failure("invalid key columns")) when element_actors[i] != null or element_counters[i] != null
        return Err(error.failure("insertion into a map")) when insert
      } else {
        return Err(error.failure("missing list object")) when object == 0
        if element_actors[i] != null or element_counters[i] != 0 {
          element = reference(element_actors[i], element_counters[i], actors.len(), counter)?
          return Err(error.failure("invalid list element")) when element / SPAN <= object / SPAN
          used[element % SPAN] = true
        }

        return Err(error.failure("missing list element")) when element == 0 and ! insert
      }

      guard let meta = metas[i] else {
        return Err(error.failure("invalid value metadata"))
      }
      let size = meta / 16
      return Err(error.failure("truncated value column")) when size > raw.len() - value_at
      let payload = raw.slice(value_at, size)
      value_at += size
      let code = codes[i] ?? -1
      return Err(error.failure("invalid value metadata")) when (code == 5 and meta.bit_and(15) != 4) or (code not in [
        1,
        5,
      ] and meta != 0)
      let action: Action = match code {
        1 => .Set(read_value(meta, payload)?),
        3 => .Delete,
        0 => .Make(.MapObject),
        2 => .Make(.ListObject),
        4 => .Make(.TextObject),
        5 => if let Whole(amount) = read_value(meta, payload)? {
          Increment(amount)
        } else {
          return Err(error.failure("invalid increment"))
        },
        6 => { return Err(error.failure("unsupported table")) },
        7 => { return Err(error.failure("unsupported mark")) },
        else => { return Err(error.failure("unsupported operation action")) },
      }
      let amount = predecessor_counts[i] ?? 0
      return Err(error.failure("insertion with a predecessor")) when insert and amount != 0
      # An editor changes an element, a counter or a value it can see.
      let replacing = key == null or code == 3 or code == 5
      return Err(error.failure("missing predecessor")) when amount == 0 and replacing and ! insert
      return Err(error.failure("insertion without a value")) when insert and (code == 3 or code == 5)
      var last = 0
      let predecessors: List[Int] = collect {
        for _ in range(amount) {
          let id = reference(predecessor_actors[cursor], predecessor_counters[cursor], actors.len(), counter)?
          return Err(error.failure("unsupported predecessor order")) when last != 0 and ! newer(id, last, actors)
          last = id
          used[id % SPAN] = true
          cursor += 1
          yield id
        }
      }
      yield Operation(object:, key:, element:, insert:, action:, predecessors:)
    }
  }
  return Err(error.failure("value column length mismatch")) when value_at != raw.len()
  return Err(error.failure("unused actor")) when false in used
  let {seq, time, message, dependencies, ..} = envelope
  Ok({
    hash: hash,
    actors: actors,
    seq: seq,
    start_op: start_op,
    time: time,
    message: message,
    dependencies: dependencies,
    operations: operations,
  })
}

pure seal(change: Change) -> Result[Sealed, Error] {
  let {actors, operations, ..} = change
  var object_actors: List[Int?] = []
  var object_counters: List[Int?] = []
  var element_actors: List[Int?] = []
  var element_counters: List[Int?] = []
  var codes: List[Int?] = []
  var metas: List[Int?] = []
  var raw = []
  var predecessor_actors: List[Int?] = []
  var predecessor_counters: List[Int?] = []
  for {object, key, element, action, predecessors, ..} in operations {
    object_actors += [if object == 0 { null } else { object % SPAN }]
    object_counters += [if object == 0 { null } else { object / SPAN }]
    element_actors += [if element == 0 { null } else { element % SPAN }]
    element_counters += [if key != null { null } else { element / SPAN }]
    let code = match action {
      Set(_) => 1,
      Make(kind) => match kind {
        MapObject => 0,
        ListObject => 2,
        TextObject => 4,
      },
      Delete => 3,
      Increment(_) => 5,
    }
    let coded = match action {
      Set(value) => code_value(value)?,
      Increment(amount) => code_value(.Whole(amount))?,
      else => Coded(0, b""),
    }
    codes += [code]
    metas += [coded.data.len() * 16 + coded.kind]
    raw += [coded.data]
    for predecessor in predecessors {
      predecessor_actors += [predecessor % SPAN]
      predecessor_counters += [predecessor / SPAN]
    }
  }

  let keys = [operation.key for operation in operations]
  let flags = [operation.insert for operation in operations]
  let counts: List[Int?] = [operation.predecessors.len() for operation in operations]
  let values = bytes.concat(raw)
  # A column without values, or of nulls only, is left out.
  let columns: List[wire.Column] = if operations.is_empty() {
    []
  } else {
    collect {
      if object_actors |> any . != null {
        yield wire.Column(wire.COL_OBJ_ACTOR, wire.encode_rle(object_actors, false)?)
        yield wire.Column(wire.COL_OBJ_COUNTER, wire.encode_rle(object_counters, false)?)
      }

      yield wire.Column(wire.COL_KEY_ACTOR, wire.encode_rle(element_actors, false)?) when element_actors
        |> any . != null
      yield wire.Column(wire.COL_KEY_COUNTER, wire.encode_delta(element_counters)?) when element_counters
        |> any . != null
      yield wire.Column(wire.COL_KEY_STRING, wire.encode_strings(keys)?) when keys |> any . != null
      yield wire.Column(wire.COL_INSERT, wire.encode_booleans(flags)?)
      yield wire.Column(wire.COL_ACTION, wire.encode_rle(codes, false)?)
      yield wire.Column(wire.COL_VALUE_META, wire.encode_rle(metas, false)?)
      yield wire.Column(wire.COL_VALUE, values) unless values.is_empty()
      yield wire.Column(wire.COL_PRED_COUNT, wire.encode_rle(counts, false)?)
      if ! predecessor_actors.is_empty() {
        yield wire.Column(wire.COL_PRED_ACTOR, wire.encode_rle(predecessor_actors, false)?)
        yield wire.Column(wire.COL_PRED_COUNTER, wire.encode_delta(predecessor_counters)?)
      }
    }
  }
  return Err(error.failure("invalid actor table")) when actors.is_empty()
  let chunk = wire.frame(
    wire.Envelope(
      dependencies: change.dependencies,
      actor: actors[0],
      seq: change.seq,
      start_op: change.start_op,
      time: change.time,
      message: change.message,
      others: actors[1..],
      columns:,
    ),
  )?
  # Whatever the decoder refuses or reads otherwise was not a valid change.
  let decoded = decode(chunk)?
  return Err(error.failure("invalid change")) when {...change, hash: decoded.hash} != decoded
  Ok({chunk: chunk, change: decoded})
}

## Encode a change. Its `hash` is ignored. Only a history can show whether the
## operations and dependencies it names exist; `edit` derives them from one.
export pure encode(change: Change) -> Result[Bytes, Error] {
  Ok(seal(change)?.chunk)
}

# ---- History ----

## Create a document without changes.
export pure empty() -> State {
  {
    actors: [],
    indexes: {},
    seqs: [],
    last_ops: [],
    changes: {},
    heads: [],
    highest: 0,
    items: {},
    totals: {},
    fields: {[0]: {}},
    values: {},
    next: {},
    views: {},
  }
}

# Add an operation to those behind a value, oldest first.
pure ranked(ids: List[Int], id: Int, actors: List[Str]) -> List[Int] {
  var at = ids.len()
  while at > 0 and newer(ids[at - 1], id, actors) {
    at -= 1
  }

  [@ids[..at], id, @ids[at..]]
}

# Apply changes whose dependencies come first. All of it is one function with
# stores in place, since a collection that was passed on is copied by the next
# store into it. `views` replaces the views of the lists that the changes touch.
pure apply(
  state: State,
  incoming: List[Change],
  chunks: List[Bytes],
  views: Map[Int, List[List[Int]]] = {},
) -> Result[State, Error] {
  var {actors, indexes, seqs, last_ops, changes, heads: tips, highest, items, totals, fields, values, next, ..} = state
  var touched: Map[Int, Int] = {}
  for index in range(incoming.len()) {
    let {hash, actors: names, seq, start_op, dependencies, operations, ..} = incoming[index]
    let home = hash.byte_slice(0, 2)
    if home not in changes {
      changes[home] = {}
    }

    continue when hash in changes[home]
    var reach = [0 for _ in actors]
    var named: Map[Int] = {}
    for dependency in dependencies {
      return Err(error.failure("repeated dependency")) when dependency in named
      named[dependency] = 1
      let shelf = dependency.byte_slice(0, 2)
      return Err(error.failure("missing dependency")) when shelf not in changes or dependency not in changes[shelf]
      let earlier = changes[shelf][dependency]
      return Err(error.failure("operation counter behind history")) when earlier.last_op >= start_op
      for i in range(earlier.reach.len()) {
        reach[i] = earlier.reach[i] when earlier.reach[i] > reach[i]
      }
    }

    # Where the change's actors stand in the state.
    let places: List[Int] = collect {
      for name in names {
        if name not in indexes {
          return Err(error.failure("actor limit exceeded")) when actors.len() >= MAX_ACTORS
          indexes[name] = actors.len()
          actors += [name]
          seqs += [0]
          last_ops += [0]
          reach += [0]
        }

        yield indexes[name]
      }
    }
    let me = places[0]
    return Err(error.failure("forked actor sequence")) when seq <= seqs[me]
    return Err(error.failure("missing actor history")) when seq != seqs[me] + 1 or reach[me] != last_ops[me]
    for i in range(operations.len()) {
      let {object: target, key, element: place, insert, action, predecessors} = operations[i]
      let counter = start_op + i
      let id = counter * SPAN + me
      # What the change made so far is in reach too.
      reach[me] = (counter - 1) * TURN
      var object = 0
      var sequence = false
      if target != 0 {
        object = target - target % SPAN + places[target % SPAN]
        let shelf = target / SPAN / SHELF
        return Err(error.failure("missing object")) when shelf not in items or object not in items[shelf]
        return Err(error.failure("unrelated object")) when target / SPAN > reach[object % SPAN] / TURN
        if let Make(kind) = items[shelf][object].action {
          sequence = kind != .MapObject
        } else {
          return Err(error.failure("missing object"))
        }
      }

      return Err(error.failure("wrong kind of object")) when sequence != (key == null)
      var element = place
      element = place - place % SPAN + places[place % SPAN] when place != 0
      if element != 0 {
        let shelf = element / SPAN / SHELF
        return Err(error.failure("missing list element")) when shelf not in items or element not in items[shelf]
        let found = items[shelf][element]
        return Err(error.failure("missing list element")) when found.object != object or found.element != element
        return Err(error.failure("unrelated list element")) when element / SPAN > reach[element % SPAN] / TURN
      }

      if insert {
        # New elements stand before older ones inserted at the same place.
        var before = if element == 0 { -object } else { element }
        var follower = 0
        loop {
          let shelf = before / SPAN / SHELF
          follower = if shelf in next and before in next[shelf] { next[shelf][before] } else { 0 }
          break when follower == 0 or ! newer(follower, id, actors)
          before = follower
        }

        for link in [{from: before, to: id}, {from: id, to: follower}] {
          let shelf = link.from / SPAN / SHELF
          if shelf not in next {
            next[shelf] = {}
          }

          next[shelf][link.from] = link.to
        }

        element = id
      }

      let shelf = element / SPAN / SHELF
      var live = []
      if key != null {
        live = fields[object][key] when key in fields[object]
      } else {
        live = values[shelf][element] when shelf in values and element in values[shelf]
        touched[object] = 1
      }

      var counted = false
      for named_id in predecessors {
        let predecessor = named_id - named_id % SPAN + places[named_id % SPAN]
        let row = predecessor / SPAN / SHELF
        return Err(error.failure("missing predecessor")) when row not in items or predecessor not in items[row]
        let earlier = items[row][predecessor]
        let elsewhere = earlier.object != object or earlier.key != key or earlier.element != element
        return Err(error.failure("predecessor of another place")) when elsewhere
        return Err(error.failure("unrelated predecessor")) when predecessor / SPAN > reach[predecessor % SPAN] / TURN
        if let .Increment(amount) = action {
          if let .Set(.Counter(start)) = earlier.action {
            counted = true
            totals[predecessor] = add_wrapping(
              if predecessor in totals {
                totals[predecessor]
              } else {
                start
              },
              amount,
            )
            continue
          }
        }

        live = [other for other in live if other != predecessor]
      }

      match action {
        Increment(_) => return Err(error.failure("increment without a counter")) unless counted
        Delete => {}
        else => {
          live = if live.is_empty() { [id] } else { ranked(live, id, actors) }
          let row = counter / SHELF
          if row not in items {
            items[row] = {}
          }

          items[row][id] = Item(object:, key:, element:, action:)
          fields[id] = {} when action == .Make(.MapObject)
        }
      }

      if key != null {
        fields[object][key] = live
      } else {
        if shelf not in values {
          values[shelf] = {}
        }

        values[shelf][element] = live
      }
    }

    let last_op = start_op + operations.len() - 1
    seqs[me] = seq
    reach[me] = last_op * TURN + seq
    last_ops[me] = reach[me]
    highest = last_op when last_op > highest
    var width = reach.len()
    while reach[width - 1] == 0 {
      width -= 1
    }

    changes[home][hash] = Applied(chunk: chunks[index], dependencies:, last_op:, reach: reach[..width])
    tips = [@[head for head in tips if head not in named], hash] |> sort
  }

  var kept: Map[Int, List[List[Int]]] = {
    object: blocks
    for {key: object, value: blocks} in state.views
    if object not in touched
  }
  for {key: object, value: blocks} in views {
    kept[object] = blocks
  }

  Ok({
    actors: actors,
    indexes: indexes,
    seqs: seqs,
    last_ops: last_ops,
    changes: changes,
    heads: tips,
    highest: highest,
    items: items,
    totals: totals,
    fields: fields,
    values: values,
    next: next,
    views: kept,
  })
}

## Apply changes that arrive in any order and any number of times. Changes
## whose dependencies are absent come back as `pending`, once each, to be
## delivered again with later changes. Any other problem is an error. One call
## with many changes is much cheaper than a call for each.
export pure deliver(state: State, chunks: List[Bytes]) -> Result[Delivery, Error] {
  return Err(error.failure("delivery limit exceeded")) when chunks.len() > MAX_DELIVERY
  let decoded = [decode(chunk)? for chunk in chunks]
  # How many dependencies each change still lacks, and who waits for a hash.
  var missing = [0 for _ in decoded]
  var waiting: Map[List[Int]] = {}
  var delivered: Map[Int] = {}
  var ready = []
  for i in range(decoded.len()) {
    let {hash, dependencies, ..} = decoded[i]
    continue when hash in delivered or knows(state, hash)
    delivered[hash] = i
    for dependency in dependencies {
      continue when knows(state, dependency)
      missing[i] += 1
      if dependency not in waiting {
        waiting[dependency] = []
      }

      waiting[dependency] += [i]
    }

    ready += [i] when missing[i] == 0
  }

  var cursor = 0
  while cursor < ready.len() {
    let {hash, ..} = decoded[ready[cursor]]
    cursor += 1
    continue when hash not in waiting
    for i in waiting[hash] {
      missing[i] -= 1
      ready += [i] when missing[i] == 0
    }
  }

  let next = apply(state, [decoded[i] for i in ready], [chunks[i] for i in ready])?
  Ok({state: next, pending: [chunks[i] for i in range(decoded.len()) if missing[i] > 0]})
}

pure knows(state: State, hash: Str) -> Bool {
  let shelf = hash.byte_slice(0, 2)
  shelf in state.changes and hash in state.changes[shelf]
}

## Return the changes a replica with these heads may lack: all that are not
## among the heads or their ancestors. Unknown heads count for nothing.
export pure changes_since(state: State, heads: List[Str]) -> List[Bytes] {
  var held: Map[Int] = {}
  var queue = [head for head in heads if knows(state, head)]
  var cursor = 0
  while cursor < queue.len() {
    let hash = queue[cursor]
    cursor += 1
    continue when hash in held
    held[hash] = 1
    queue += state.changes[hash.byte_slice(0, 2)][hash].dependencies
  }

  [record.chunk for {value: shelf} in state.changes for {key: hash, value: record} in shelf if hash not in held]
}

## Write a document as a file: its changes one after another, which Automerge can load.
export pure save(state: State) -> Result[Bytes, Error] {
  let chunks = changes_since(state, [])
  return Err(error.failure("delivery limit exceeded")) when chunks.len() > MAX_DELIVERY
  let data = bytes.concat(chunks)
  return Err(error.failure("file limit exceeded")) when data.len() > MAX_FILE_BYTES
  Ok(data)
}

## Read a file of changes in any order. Automerge's own `save` writes another form, one
## compressed document, which is refused; its `getAllChanges` gives the changes.
export pure load(data: Bytes) -> Result[State, Error] {
  return Err(error.failure("file limit exceeded")) when data.len() > MAX_FILE_BYTES
  let {state, pending} = deliver(empty(), wire.split(data, MAX_DELIVERY)?)?
  return Err(error.failure("missing dependency")) unless pending.is_empty()
  Ok(state)
}

## Check a state that was not made by this module. The changes it holds are
## applied again from nothing, which checks their hashes, their dependencies
## and every reference, and must lead to the same state.
export pure validate(state: State) -> Result[State, Error] {
  let nothing = [0 for _ in state.actors]
  let indexes = {[state.actors[i]]: i for i in range(state.actors.len())}
  let fresh: State = {...empty(), actors: state.actors, indexes: indexes, seqs: nothing, last_ops: nothing}
  let {state: again, pending} = deliver(fresh, changes_since(state, []))?
  return Err(error.failure("invalid state: missing dependency")) unless pending.is_empty()
  return Err(error.failure("invalid state: unused actor")) when 0 in again.seqs
  let same = {...again, views: state.views} == state
  return Err(error.failure("invalid state: it differs from its changes")) unless same
  for {key: object, value: blocks} in state.views {
    let shown = visible(again, object)
    let flat = [
      id
      for block in shown
      for id in block
    ]
    return Err(error.failure("invalid state: list view")) when flat != [id for block in blocks for id in block]
    return Err(error.failure("invalid state: list view")) when blocks.is_empty() or object not in sequences(again)
  }

  Ok(state)
}

pure sequences(state: State) -> Map[Int, Int] {
  {id: 1 for {value: shelf} in state.items for {key: id, value: item} in shelf if item.action == .Make(.ListObject) or item.action == .Make(
    .TextObject,
  )}
}

# ---- Reading ----

pure action_of(state: State, id: Int) -> Action {
  state.items[id / SPAN / SHELF][id].action
}

pure behind(state: State, object: Int, key: Str?, element: Int) -> List[Int] {
  guard key == null else {
    let map = state.fields[object]
    return if key in map { map[key] } else { [] }
  }

  let shelf = element / SPAN / SHELF
  if shelf in state.values and element in state.values[shelf] {
    state.values[shelf][element]
  } else {
    []
  }
}

# The visible elements of a sequence in blocks. There is always at least one.
pure visible(state: State, object: Int) -> List[List[Int]] {
  var blocks = []
  var block = []
  var at = -object
  loop {
    let shelf = at / SPAN / SHELF
    break when shelf not in state.next or at not in state.next[shelf]
    at = state.next[shelf][at]
    break when at == 0
    let row = at / SPAN / SHELF
    continue when state.values[row][at].is_empty()
    block += [at]
    if block.len() == SHELF {
      blocks += [block]
      block = []
    }
  }

  [@blocks, block]
}

pure entry(state: State, id: Int) -> Entry {
  let action = action_of(state, id)
  let name = f"{id / SPAN}@{state.actors[id % SPAN]}"
  if let .Set(.Counter(start)) = action {
    Entry(name, .Set(.Counter(if id in state.totals { state.totals[id] } else { start })))
  } else {
    Entry(name, action)
  }
}

pure entries(state: State, ids: List[Int]) -> List[Entry] {
  [entry(state, id) for id in ids]
}

## Return the sorted hashes of the changes that no applied change depends on.
export pure heads(state: State) -> List[Str] {
  state.heads
}

## Return the values at the end of a path, oldest first. Each step goes on
## from the value that Automerge shows. The result is empty for an absent key.
export pure conflicts(state: State, path: List[Step]) -> Result[List[Entry], Error] {
  return Err(error.failure("empty path")) when path.is_empty()
  var object = 0
  var ids = []
  for depth in range(path.len()) {
    if depth > 0 {
      return Err(error.failure("path leaves the document")) when ids.is_empty()
      object = ids[-1]
    }

    let kind = if object == 0 { Make(.MapObject) } else { action_of(state, object) }
    match path[depth] {
      Key(name) => {
        return Err(error.failure("not a map")) when kind != .Make(.MapObject)
        ids = behind(state, object, name, 0)
      }
      At(index) => {
        return Err(error.failure("not a list")) unless kind == .Make(.ListObject) or kind == .Make(.TextObject)
        let elements = [
          id
          for block in if object in state.views { state.views[object] } else { visible(state, object) }
          for id in block
        ]
        return Err(error.failure("list index out of range")) when index < 0 or index >= elements.len()
        ids = behind(state, object, null, elements[index])
      }
    }
  }

  Ok(entries(state, ids))
}

## Return every object that the document still holds, conflicting ones
## included, by Automerge's object id. The root map is `_root`.
export pure objects(state: State) -> Map[ObjectView] {
  var found: Map[ObjectView] = {}
  var queue = [0]
  var cursor = 0
  while cursor < queue.len() {
    let object = queue[cursor]
    cursor += 1
    var kind: Kind = .MapObject
    if object != 0 {
      if let .Make(made) = action_of(state, object) {
        kind = made
      }
    }

    var fields: Map[List[Entry]] = {}
    var ids = []
    let elements: List[List[Entry]] = collect {
      if kind == .MapObject {
        for {key, value: live} in state.fields[object] {
          fields[key] = entries(state, live) unless live.is_empty()
          ids += live
        }
      } else {
        for block in visible(state, object) {
          for element in block {
            let live = state.values[element / SPAN / SHELF][element]
            yield entries(state, live)
            ids += live
          }
        }
      }
    }

    for id in ids {
      if let .Make(_) = action_of(state, id) {
        queue += [id]
      }
    }

    let name = if object == 0 { "_root" } else { f"{object / SPAN}@{state.actors[object % SPAN]}" }
    found[name] = ObjectView(kind:, fields:, elements:)
  }

  found
}

## Return the document as plain values: what Automerge shows at each place.
## Text is one string, in which an object stands as U+FFFC. Byte strings are
## hex, and times are milliseconds. It takes time in proportion to the square of
## the nesting depth, because XSH walks a value that is stored in another one.
export pure show(state: State) -> Map[Any] {
  var order = [0]
  var cursor = 0
  while cursor < order.len() {
    let object = order[cursor]
    cursor += 1
    for id in winners(state, object) {
      if let .Make(_) = action_of(state, id) {
        order += [id]
      }
    }
  }

  # Objects come after those that hold them, so going back meets them first.
  var plain: Map[Int, Any] = {}
  for i in range(order.len()) {
    let object = order[order.len() - 1 - i]
    let ids = winners(state, object)
    var kind: Action = .Make(.MapObject)
    kind = action_of(state, object) when object != 0
    if kind == .Make(.TextObject) {
      let pieces: List[Str] = collect {
        for id in ids {
          if let Set(value) = action_of(state, id) {
            if let Text(letter) = value {
              yield letter
            } else {
              yield "￼"
            }
          } else {
            yield "￼"
          }
        }
      }
      plain[object] = pieces.join("")
    } else if kind == .Make(.ListObject) {
      let elements: List[Any] = collect {
        for id in ids {
          yield if id in plain { plain[id] } else { scalar(entry(state, id).action) }
        }
      }

      plain[object] = elements
    } else {
      var fields: Map[Any] = {}
      for id in ids {
        fields[state.items[id / SPAN / SHELF][id].key ?? ""] = if id in plain {
          plain[id]
        } else {
          scalar(entry(state, id).action)
        }
      }

      plain[object] = fields
    }
  }

  let root: Map[Any] = plain[0].require()?
  root
}

# The operation behind the value shown at each key or element of an object.
pure winners(state: State, object: Int) -> List[Int] {
  if object in state.fields {
    [live[-1] for {value: live} in state.fields[object] if ! live.is_empty()]
  } else {
    [state.values[element / SPAN / SHELF][element][-1] for block in visible(state, object) for element in block]
  }
}

pure scalar(action: Action) -> Any {
  if let Set(value) = action {
    match value {
      Text(text) => text
      Whole(number) => number
      Unsigned(number) => number
      Counter(number) => number
      Time(number) => number
      Real(number) => number
      Truth(flag) => flag
      Blob(data) => data.hex()
      Nothing => null
    }
  } else {
    null
  }
}

# ---- Editing ----

## Return the insertions that write `text`, one for each Unicode scalar.
export pure letters(text: Str) -> List[Action] {
  [.Set(.Text(letter)) for letter in text]
}

## Make one change from edits that apply in order, each to the result of those
## before it. The change depends on the state's heads and takes the next
## operation counters. As in Automerge, writing the value that a place already
## shows only deletes the values in conflict with it. If there are none, it
## makes no operation, nor does deleting an absent key. A change without
## operations is an error.
export pure edit(state: State, actor: Str, edits: List[Edit], time: Int, message = "") -> Result[LocalChange, Error] {
  let {highest, ..} = state
  let me = if actor in state.indexes { state.indexes[actor] } else { state.actors.len() }
  var counter = highest + 1
  var operations: List[Operation] = []
  # What this change made, and the operations behind the places it touched.
  var made: Map[Int, Action] = {}
  var totals: Map[Int, Int] = {}
  var live: Map[List[Int]] = {}
  # The visible elements of the lists it touched. The current one is in `blocks`.
  var views: Map[Int, List[List[Int]]] = {}
  var blocks = []
  var open = 0
  for item in edits {
    let {path, inserting, actions} = match item {
      Put(path, action) => Place(path:, inserting: false, actions: [action]),
      Insert(path, actions) => Place(path:, inserting: true, actions:),
    }
    return Err(error.failure("empty path")) when path.is_empty()
    var object = 0
    var key = null
    var element = 0
    var slot = ""
    var block = 0
    var offset = 0
    for depth in range(path.len()) {
      let ending = depth == path.len() - 1
      if depth > 0 {
        let ids = live[slot]
        return Err(error.failure("path leaves the document")) when ids.is_empty()
        object = ids[-1]
      }

      var kind: Action = .Make(.MapObject)
      if object != 0 {
        kind = if object in made { made[object] } else { action_of(state, object) }
      }

      key = null
      element = 0
      match path[depth] {
        Key(name) => {
          return Err(error.failure("not a map")) when kind != .Make(.MapObject)
          return Err(error.failure("insertion into a map")) when ending and inserting
          key = name
          slot = f"{object}/{name}"
        }
        At(index) => {
          return Err(error.failure("not a list")) unless kind == .Make(.ListObject) or kind == .Make(.TextObject)
          if open != object {
            views[open] = blocks when open != 0
            blocks = if object in views {
              views[object]
            } else if object in made {
              [[]]
            } else if object in state.views {
              state.views[object]
            } else {
              visible(state, object)
            }
            open = object
          }

          # An insertion may stand at the end, and joins the block before it.
          let room = if ending and inserting { 1 } else { 0 }
          return Err(error.failure("list index out of range")) when index < 0
          block = 0
          offset = index
          while block < blocks.len() and offset >= blocks[block].len() + room {
            offset -= blocks[block].len()
            block += 1
          }

          return Err(error.failure("list index out of range")) when block == blocks.len()
          if room == 1 {
            element = blocks[block][offset - 1] when offset > 0
          } else {
            element = blocks[block][offset]
          }

          slot = f"{element}"
        }
      }

      break when ending and inserting
      if slot not in live {
        let fresh = object in made or element in made
        live[slot] = if fresh { [] } else { behind(state, object, key, element) }
      }
    }

    return Err(error.failure("operation limit exceeded")) when actions.len() > MAX_OPERATIONS - operations.len()
    if inserting {
      for action in actions {
        match action {
          Set(_) => {}
          Make(_) => {}
          else => return Err(error.failure("insertion without a value"))
        }

        let id = counter * SPAN + me
        operations += [Operation(object:, key: null, element:, insert: true, action:, predecessors: [])]
        made[id] = action
        live[f"{id}"] = [id]
        blocks[block] = if offset == blocks[block].len() {
          [@blocks[block], id]
        } else {
          [@blocks[block][..offset], id, @blocks[block][offset..]]
        }
        offset += 1
        if blocks[block].len() == BLOCK {
          let full = blocks[block]
          blocks = [@blocks[..block], full[..BLOCK / 2], full[BLOCK / 2..], @blocks[block + 1..]]
          if offset > BLOCK / 2 {
            block += 1
            offset -= BLOCK / 2
          }
        }

        element = id
        counter += 1
      }

      continue
    }

    let action = actions[0]
    let predecessors = live[slot]
    let id = counter * SPAN + me
    match action {
      Set(_) => {
        if ! predecessors.is_empty() {
          let old = predecessors[-1]
          let written = if old in made { made[old] } else { action_of(state, old) }
          var now = written
          if let .Set(.Counter(_)) = written {
            now = .Set(.Counter(totals[old])) when old in totals
            now = .Set(.Counter(state.totals[old])) when old not in totals and old in state.totals
          }

          if now == action {
            # The value stays, and what conflicts with it goes.
            continue when predecessors.len() == 1
            operations += [
              Operation(
                object:,
                key:,
                element:,
                insert: false,
                action: .Delete,
                predecessors: predecessors[..predecessors.len() - 1],
              ),
            ]
            counter += 1
            live[slot] = [old]
            continue
          }
        }

        made[id] = action
        live[slot] = [id]
      }
      Make(_) => {
        made[id] = action
        live[slot] = [id]
      }
      Delete => {
        continue when predecessors.is_empty()
        live[slot] = []
        if key == null {
          blocks[block] = [@blocks[block][..offset], @blocks[block][offset + 1..]]
        }
      }
      Increment(amount) => {
        let counters: List[Int] = collect {
          for old in predecessors {
            let written = if old in made { made[old] } else { action_of(state, old) }
            if let .Set(.Counter(start)) = written {
              let total = if old in totals {
                totals[old]
              } else if old in state.totals {
                state.totals[old]
              } else {
                start
              }
              totals[old] = wire.add_checked(total, amount)?
              yield old
            }
          }
        }

        return Err(error.failure("not a counter")) when counters.is_empty()
        live[slot] = counters
      }
    }

    operations += [Operation(object:, key:, element:, insert: false, action:, predecessors:)]
    counter += 1
  }

  return Err(error.failure("change has no operations")) when operations.is_empty()
  views[open] = blocks when open != 0
  # A change lists its author first and then the other actors it refers to.
  var used: Map[Int, Int] = {}
  for operation in operations {
    for id in [operation.object, operation.element, @operation.predecessors] {
      used[id % SPAN] = 1 when id != 0 and id % SPAN != me
    }
  }

  let others = used.keys() |> sort-by state.actors[.]
  var places: Map[Int, Int] = {[me]: 0}
  for other in others {
    places[other] = places.len()
  }

  let local = [
    Operation(
      object: if operation.object == 0 {
        0
      } else {
        operation.object - operation.object % SPAN + places[operation.object % SPAN]
      },
      key: operation.key,
      element: if operation.element == 0 {
        0
      } else {
        operation.element - operation.element % SPAN + places[operation.element % SPAN]
      },
      insert: operation.insert,
      action: operation.action,
      predecessors: [
        id - id % SPAN + places[id % SPAN]
        for id in operation.predecessors
      ],
    )
    for operation in operations
  ]
  let sealed = seal(
    Change(
      hash: "",
      actors: [actor, @[state.actors[other] for other in others]],
      seq: (if me < state.seqs.len() { state.seqs[me] } else { 0 }) + 1,
      start_op: highest + 1,
      time:,
      message:,
      dependencies: state.heads,
      operations: local,
    ),
  )?
  Ok({state: apply(state, [sealed.change], [sealed.chunk], views)?, change: sealed.chunk})
}
