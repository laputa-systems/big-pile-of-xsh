##! Typed protobuf messages driven by a schema.Pool.
##! `decode` and `encode` handle nested messages, groups, enums, maps,
##! oneof, packed and unpacked repeated fields, field presence, required
##! fields and unknown fields. A repeated occurrence of a singular message
##! field merges into the earlier one. Input size and nesting are bounded.

use bytes
use xgrpc.message
use xgrpc.schema
use xgrpc.wire

## Why a typed message could not be read, built or written.
export error TypedError =
  TooLarge(limit: Int) |
  TooDeep(limit: Int) |
  Wire(error: wire.WireError) |
  BadPacked(field: Str) |
  BadUtf8(field: Str) |
  UnmatchedGroup(number: Int) |
  MissingRequired(field: Str) |
  UnknownType(name: Str) |
  UnknownField(name: Str) |
  UnsupportedType(name: Str, detail: Str) |
  TypeMismatch(field: Str) |
  OutOfRange(field: Str)

## One field value. Singular scalars and list items use `Scalar`, messages
## and groups `Node`, repeated fields `Items` and maps `Dict`. A Dict is
## keyed by `key_text` of the entry's key.
export enum Value {
    Scalar(message.Value),
    Node(Message),
    Items(List[Value]),
    Dict(Map[Pair]),
}

## One map entry.
export type Pair = {key: message.Value, value: Value}

## A message. `fields` holds present fields by number. `unknown` keeps
## each unrecognized field as the bytes it arrived in, in order. A MessageSet
## has only `unknown`, with one item for each type id.
export type Message = {type_name: Str, fields: Map[Int, Value], unknown: List[Bytes]}

## Bounds for one decode or encode.
export type Limits = {max_bytes: Int, max_depth: Int}

## 4 MiB and 100 levels below the outermost message, the usual defaults of
## gRPC and protobuf. A map entry counts as a level.
export const DEFAULT_LIMITS: Limits = Limits(max_bytes: 4194304, max_depth: 100)

type Tag = {number: Int, wire: Int, size: Int}

type Step = {message: Message, size: Int}

type Item = {type_id: Int?, body: Bytes?, size: Int}

type SetPart = {data: Bytes, is_group: Bool}

pure lift(result) {
  match result {
    Ok(v) => v
    Err(e) => return Err(TypedError.Wire(error: e))
  }
}

pure is_message(field: schema.Field) -> Bool {
  field.desc.kind == .Nested
}

pure wire_of(field: schema.Field) -> Int {
  match field.desc.kind {
    message.Fixed64 | .Sfixed64 | .F64 => 1
    message.Fixed32 | .Sfixed32 | .F32 => 5
    message.StrKind | .BytesKind => 2
    message.Nested => if field.group { 3 } else { 2 }
    else => 0
  }
}

## The message type called `name`, unless it uses an unsupported encoding.
export pure type_of(pool: schema.Pool, name: Str) -> Result[schema.MessageType, TypedError] {
  if let Ok(found) = pool.messages.get(name) {
    if found.message_set and ! found.fields.is_empty() {
      fail .UnsupportedType(name:, detail: "fields in a MessageSet")
    }

    return Ok(found)
  }

  Err(.UnknownType(name:))
}

## A message with no fields set.
export pure empty(pool: schema.Pool, name: Str) -> Result[Message, TypedError] {
  let found = type_of(pool, name)?
  Ok(blank(found.name))
}

pure blank(type_name: Str) -> Message {
  Message(type_name:, fields: {}, unknown: [])
}

## Text that identifies a map key within one map.
export pure key_text(key: message.Value) -> Str {
  match key {
    message.Number(n) => f"{n}"
    message.Unsigned(hi, lo) => f"u{word_hex(hi)}{word_hex(lo)}"
    message.Flag(b) => if b { "true" } else { "false" }
    message.Text(s) => f"s{s}"
    else => ""
  }
}

pure word_hex(word: Int) -> Str {
  if let Ok(raw) = bytes.pack_be(word, 4) { raw.hex() } else { "" }
}

## The zero of a scalar kind.
export pure zero_of(kind: message.Kind) -> message.Value {
  match kind {
    message.UInt32 | .UInt64 | .Fixed32 | .Fixed64 => .Unsigned(0, 0)
    message.F32 | .F64 => .Real(0.0)
    message.Boolean => .Flag(false)
    message.StrKind => .Text("")
    message.BytesKind => .Blob(b"")
    message.EnumKind => .EnumValue(0)
    else => .Number(0)
  }
}

## Whether a value is the zero of its kind, which a field without presence does
## not store. Negative zero is not.
export pure is_zero(value: message.Value) -> Bool {
  match value {
    message.Number(n) => n == 0
    message.EnumValue(n) => n == 0
    message.Unsigned(hi, lo) => hi == 0 and lo == 0
    message.Real(f) => f == 0.0 and 1.0 / f > 0.0
    message.Flag(b) => ! b
    message.Text(s) => s == ""
    message.Blob(b) => b.is_empty()
    else => false
  }
}

# A varint keeps its low 32 bits when the field is narrower.
pure low_int32(lo: Int) -> Int {
  if lo >= 2147483648 { lo - 4294967296 } else { lo }
}

pure scalar_varint(kind: message.Kind, hi: Int, lo: Int) -> Result[message.Value, TypedError] {
  match kind {
    message.Int32 => Ok(.Number(low_int32(lo)))
    message.Int64 => Ok(.Number(hi.word_shl(32).word_or(lo)))
    message.UInt32 => Ok(.Unsigned(0, lo))
    message.UInt64 => Ok(.Unsigned(hi, lo))
    message.Sint32 => Ok(.Number(lift(wire.zigzag32(0, lo))?))
    message.Sint64 => Ok(.Number(lift(wire.zigzag64(hi, lo))?))
    message.Boolean => Ok(.Flag(hi != 0 or lo != 0))
    else => Ok(.EnumValue(low_int32(lo)))
  }
}

pure scalar_fixed32(kind: message.Kind, bits: Int) -> Result[message.Value, TypedError] {
  match kind {
    message.Fixed32 => Ok(.Unsigned(0, bits))
    message.Sfixed32 => Ok(.Number(low_int32(bits)))
    else => Ok(.Real(lift(wire.fixed32_to_float(bits))?))
  }
}

pure scalar_fixed64(kind: message.Kind, hi: Int, lo: Int) -> Result[message.Value, TypedError] {
  match kind {
    message.Fixed64 => Ok(.Unsigned(hi, lo))
    message.Sfixed64 => Ok(.Number(hi.word_shl(32).word_or(lo)))
    else => Ok(.Real(lift(wire.fixed64_to_float(hi, lo))?))
  }
}

pure read_scalar(field: schema.Field, input: wire.WireValue) -> Result[message.Value, TypedError] {
  match input {
    wire.Varint(hi, lo) => scalar_varint(field.desc.kind, hi, lo)
    wire.Fixed32(bits) => scalar_fixed32(field.desc.kind, bits)
    wire.Fixed64(hi, lo) => scalar_fixed64(field.desc.kind, hi, lo)
    wire.Payload(payload) => {
      return Ok(.Blob(payload)) when field.desc.kind == .BytesKind

      if let Ok(text) = payload.utf8() { Ok(.Text(text)) } else { Err(.BadUtf8(field: field.desc.name)) }
    }
  }
}

# The body of a packed field, item by item.
pure read_packed(field: schema.Field, body: Bytes) -> Result[List[message.Value], TypedError] {
  let wire_type = wire_of(field)
  let kind = field.desc.kind
  let width = if wire_type == 5 { 4 } else if wire_type == 1 { 8 } else { 1 }
  fail .BadPacked(field: field.desc.name) when body.len() % width != 0
  var offset = 0
  let items: List[message.Value] = collect {
    while offset < body.len() {
      if wire_type == 0 {
        let next = lift(wire.decode_varint(body.slice(offset, body.len() - offset)))?
        yield scalar_varint(kind, next.hi, next.lo)?
        offset += next.size
      } else if wire_type == 5 {
        yield scalar_fixed32(kind, word_at(body, offset)?)?
        offset += 4
      } else {
        yield scalar_fixed64(kind, word_at(body, offset + 4)?, word_at(body, offset)?)?
        offset += 8
      }
    }
  }

  Ok(items)
}

pure word_at(data: Bytes, offset: Int) -> Result[Int, TypedError] {
  if let Ok(word) = bytes.unpack_le(data, 4, offset:) { Ok(word) } else { Err(.Wire(error: .Truncated())) }
}

pure read_tag(data: Bytes) -> Result[Tag, TypedError] {
  let tag = lift(wire.decode_varint(data))?
  let number = tag.hi * 536870912 + tag.lo / 8
  let wire_type = tag.lo % 8
  fail .Wire(error: .BadFieldNumber(number:)) when number < 1 or number > 536870911
  fail .Wire(error: .TooLong()) when tag.size > wire.MAX_TAG_BYTES
  fail .Wire(error: .BadWireType(wire: wire_type)) when wire_type > 5
  Ok(Tag(number:, wire: wire_type, size: tag.size))
}

# The size of an unrecognized group, end tag included.
pure skip_group(data: Bytes, number: Int, depth: Int, limits: Limits) -> Result[Int, TypedError] {
  fail .TooDeep(limit: limits.max_depth) when depth > limits.max_depth
  var offset = 0
  while offset < data.len() {
    let rest = data.slice(offset, data.len() - offset)
    let tag = read_tag(rest)?
    if tag.wire == 4 {
      fail .UnmatchedGroup(number: tag.number) when tag.number != number
      return Ok(offset + tag.size)
    }

    if tag.wire == 3 {
      let inner = rest.slice(tag.size, rest.len() - tag.size)
      offset += tag.size + skip_group(inner, tag.number, depth + 1, limits)?
    } else {
      offset += lift(wire.decode_field(rest))?.size
    }
  }

  Err(.Wire(error: .Truncated()))
}

pure is_known_enum(pool: schema.Pool, field: schema.Field, value: message.Value) -> Bool {
  if let .EnumValue(number) = value {
    if let Ok(found) = pool.enums.get(field.desc.type_name) {
      return ! found.closed or found.names.get(number) is Ok(_)
    }
  }

  true
}

# Read the occurrences of one message in turn, merging their fields into
# `start`. `group` is the number of the enclosing group, or zero when each
# body ends with its data. The returned size is that of the last body.
#
# Every step takes time independent of what was read before. Singular
# messages that occur again are therefore collected and read together, and
# `lists` and `dicts` are tested with `in`: a `get` there makes the next
# store copy the whole collection.
pure read_body(
  pool: schema.Pool,
  start: Message,
  bodies: List[Bytes],
  group: Int,
  depth: Int,
  limits: Limits,
) -> Result[Step, TypedError] {
  fail .TooDeep(limit: limits.max_depth) when depth > limits.max_depth
  let own = type_of(pool, start.type_name)?
  return read_set(start, bodies, group, depth, limits) when own.message_set

  var fields = start.fields
  var unknown = start.unknown
  var lists: Map[Int, List[Value]] = {}
  var dicts: Map[Int, Map[Pair]] = {}
  var repeats: Map[Int, List[Bytes]] = {}
  var offset = 0
  for data in bodies {
    offset = 0
    var is_open = group != 0
    while offset < data.len() {
      let rest = data.slice(offset, data.len() - offset)
      let tag = read_tag(rest)?
      if tag.wire == 4 {
        fail .UnmatchedGroup(number: tag.number) when tag.number != group
        offset += tag.size
        is_open = false
        break
      }

      var payload = b""
      var input: wire.WireValue = .Fixed32(0)
      var size = tag.size
      if tag.wire == 3 {
        payload = rest.slice(tag.size, rest.len() - tag.size)
      } else {
        let next = lift(wire.decode_field(rest))?
        input = next.field.wire
        size = next.size
        if let .Payload(body) = input { payload = body }
      }

      # A field whose wire type does not fit its declaration is unknown.
      let declared = own.fields.get(tag.number)
      var is_packed = false
      var is_match = false
      if let Ok(field) = declared {
        let expected = wire_of(field)
        is_packed = tag.wire == 2 and expected != 2 and expected != 3 and field.desc.repeated
        is_match = is_packed or tag.wire == expected
      }

      if ! is_match {
        size += skip_group(payload, tag.number, depth + 1, limits)? when tag.wire == 3
        unknown += [rest.slice(0, size)]
        offset += size
        continue
      }

      let number = tag.number
      let field = own.fields[number]
      let raw = rest.slice(0, size)
      var is_member = false
      if is_message(field) {
        let target = field.desc.type_name
        if ! field.desc.repeated {
          is_member = field.oneof != null
          if field.group and number not in fields and number not in repeats {
            let step = read_body(pool, blank(target), [payload], number, depth + 1, limits)?
            fields[number] = Node(step.message)
            size += step.size
          } else {
            size += skip_group(payload, number, depth + 1, limits)? when field.group
            if number not in repeats { repeats[number] = [] }
            repeats[number] += [payload]
          }
        } else if field.map {
          let entry = read_body(pool, blank(target), [payload], 0, depth + 1, limits)?.message
          let pair = pair_of(pool, target, entry)?
          if let unlisted = foreign_number(pool, own_value(pool, target)?, pair.value) {
            let head = write_scalar(pool, type_of(pool, target)?.fields[1], pair.key)?
            let tail = lift(wire.encode_enum_field(2, unlisted))?
            unknown += [lift(wire.encode_length_delimited(number, bytes.concat([head, tail])))?]
          } else {
            if number not in dicts { dicts[number] = dict_of(fields, number) }
            dicts[number][key_text(pair.key)] = pair
          }
        } else {
          if number not in lists { lists[number] = items_of(fields, number) }
          let step = read_body(pool, blank(target), [payload], if field.group { number } else { 0 }, depth + 1, limits)?
          lists[number] += [Node(step.message)]
          size += step.size when field.group
        }
      } else if field.desc.repeated {
        if number not in lists { lists[number] = items_of(fields, number) }
        let items = if is_packed { read_packed(field, payload)? } else { [read_scalar(field, input)?] }
        for item in items {
          if is_known_enum(pool, field, item) {
            lists[number] += [Scalar(item)]
          } else {
            unknown += [lift(wire.encode_enum_field(number, message.int_of(item) ?? 0))?]
          }
        }
      } else {
        let item = read_scalar(field, input)?
        if ! own.map_entry and ! is_known_enum(pool, field, item) {
          unknown += [raw]
        } else if ! field.presence and is_zero(item) {
          fields = fields.remove(number)
        } else {
          is_member = field.oneof != null
          fields[number] = Scalar(item)
        }
      }

      if is_member {
        for sibling in siblings(own, field) {
          fields = fields.remove(sibling)
          if sibling in repeats {
            # What a later member replaces still has to be valid.
            let _ = read_repeats(pool, own.fields[sibling], null, repeats[sibling], depth, limits)?
            repeats = repeats.remove(sibling)
          }
        }
      }

      offset += size
    }

    fail .Wire(error: .Truncated()) when is_open
  }

  for {key, value} in repeats {
    let earlier = if key in fields { fields[key] } else { null }
    fields[key] = read_repeats(pool, own.fields[key], earlier, value, depth, limits)?
  }

  for {key, value} in lists {
    fields[key] = Items(value) when ! value.is_empty()
  }

  for {key, value} in dicts { fields[key] = Dict(value) }
  Ok(Step(Message(type_name: start.type_name, fields:, unknown:), offset))
}

# One item of a MessageSet, end tag included. The first type id and the first
# message count. Null means that one of them is absent.
pure read_item(data: Bytes, depth: Int, limits: Limits) -> Result[Item, TypedError] {
  var type_id: Int? = null
  var body: Bytes? = null
  var offset = 0
  while offset < data.len() {
    let rest = data.slice(offset, data.len() - offset)
    let tag = read_tag(rest)?
    if tag.wire == 4 {
      fail .UnmatchedGroup(number: tag.number) when tag.number != 1
      return Ok(Item(type_id:, body:, size: offset + tag.size))
    }

    if tag.wire == 3 {
      let inner = rest.slice(tag.size, rest.len() - tag.size)
      offset += tag.size + skip_group(inner, tag.number, depth + 1, limits)?
      continue
    }

    let next = lift(wire.decode_field(rest))?
    match next.field.wire {
      wire.Varint(_, lo) => if tag.number == 2 and type_id == null { type_id = lo }
      wire.Payload(found) => if tag.number == 3 and body == null { body = found }
      else => ()
    }

    offset += next.size
  }

  Err(.Wire(error: .Truncated()))
}

# A MessageSet is a list of items, each with a type id and a message. A field with
# a length is another way to write one. The messages of one type id follow each
# other in a single item, which merges them for the reader. Their bytes are not
# looked at, because extensions are not registered. Other fields stay as they are.
pure read_set(start: Message, bodies: List[Bytes], group: Int, depth: Int, limits: Limits) -> Result[Step, TypedError] {
  var items: Map[Int, List[Bytes]] = {}
  var others: List[Bytes] = []
  var offset = 0
  let parts = [
    @[SetPart(data, is_group: false) for data in start.unknown],
    @[SetPart(data, is_group: group != 0) for data in bodies],
  ]
  for {data, is_group} in parts {
    offset = 0
    var is_open = is_group
    while offset < data.len() {
      let rest = data.slice(offset, data.len() - offset)
      let tag = read_tag(rest)?
      if tag.wire == 4 {
        fail .UnmatchedGroup(number: tag.number) when ! is_group or tag.number != group
        offset += tag.size
        is_open = false
        break
      }

      if tag.wire == 3 {
        let inner = rest.slice(tag.size, rest.len() - tag.size)
        if tag.number == 1 {
          let item = read_item(inner, depth + 1, limits)?
          offset += tag.size + item.size
          guard let type_id = item.type_id else { continue }
          guard let body = item.body else { continue }
          if type_id not in items { items[type_id] = [] }
          items[type_id] += [body]
        } else {
          let size = tag.size + skip_group(inner, tag.number, depth + 1, limits)?
          others += [rest.slice(0, size)]
          offset += size
        }

        continue
      }

      let next = lift(wire.decode_field(rest))?
      offset += next.size
      if let .Payload(body) = next.field.wire {
        if tag.number > 3 {
          if tag.number not in items { items[tag.number] = [] }
          items[tag.number] += [body]
          continue
        }
      }

      others += [rest.slice(0, next.size)]
    }

    fail .Wire(error: .Truncated()) when is_open
  }

  let written: List[Bytes] = collect {
    for {key, value} in items {
      let head = lift(wire.encode_varint_field(2, 0, key))?
      let body = lift(wire.encode_length_delimited(3, bytes.concat(value)))?
      yield bytes.concat([b"\x0b", head, body, b"\x0c"])
    }
  }

  Ok(Step(Message(start.type_name, {}, written + others), offset))
}

# The bodies of a singular message field, merged into its earlier value.
pure read_repeats(
  pool: schema.Pool,
  field: schema.Field,
  earlier: Value?,
  bodies: List[Bytes],
  depth: Int,
  limits: Limits,
) -> Result[Value, TypedError] {
  var start = blank(field.desc.type_name)
  if let value = earlier {
    if let Node(node) = value { start = node }
  }

  let group = if field.group { field.desc.number } else { 0 }
  Ok(Node(read_body(pool, start, bodies, group, depth + 1, limits)?.message))
}

# The other members of the field's oneof.
pure siblings(own: schema.MessageType, field: schema.Field) -> List[Int] {
  guard let index = field.oneof else { return [] }
  [member for member in own.oneofs[index].members if member != field.desc.number]
}

pure items_of(fields: Map[Int, Value], number: Int) -> List[Value] {
  if let Ok(value) = fields.get(number) {
    if let Items(items) = value { return items }
  }

  []
}

pure dict_of(fields: Map[Int, Value], number: Int) -> Map[Pair] {
  if let Ok(value) = fields.get(number) {
    if let Dict(entries) = value { return entries }
  }

  {}
}

pure own_value(pool: schema.Pool, entry: Str) -> Result[schema.Field, TypedError] {
  Ok(type_of(pool, entry)?.fields[2])
}

# An entry whose closed enum value is unrecognized becomes unknown as a whole,
# like Proto2UnknownEnumThrowsAwayUnknownData in protobuf's map_test.inc.
pure foreign_number(pool: schema.Pool, field: schema.Field, value: Value) -> Int? {
  if let Scalar(item) = value {
    return message.int_of(item) when ! is_known_enum(pool, field, item)
  }

  null
}

# A map entry with absent parts filled in. Its other unknown fields are dropped.
pure pair_of(pool: schema.Pool, name: Str, entry: Message) -> Result[Pair, TypedError] {
  let own = type_of(pool, name)?
  var key = zero_of(own.fields[1].desc.kind)
  if let Ok(value) = entry.fields.get(1) {
    if let Scalar(found) = value { key = found }
  }

  let target = own.fields[2]
  let fallback = if is_message(target) {
    Node(blank(target.desc.type_name))
  } else {
    Scalar(zero_of(target.desc.kind))
  }
  Ok(Pair(key:, value: entry.fields.get(2) ?? fallback))
}

## Fails when a required field is absent at any level.
export pure check_required(pool: schema.Pool, item: Message) -> Result[Unit, TypedError] {
  return when ! pool.has_required

  let own = type_of(pool, item.type_name)?
  for {key, value} in own.fields {
    if value.required and item.fields.get(key) is Err(_) {
      fail .MissingRequired(field: f"{own.name}.{value.desc.name}")
    }
  }

  for value in item.fields.values() { check_value(pool, value) }
  Ok()
}

pure check_value(pool: schema.Pool, value: Value) -> Result[Unit, TypedError] {
  match value {
    Scalar(_) => ()
    Node(inner) => check_required(pool, inner)
    Items(items) => for item in items { check_value(pool, item) }
    Dict(entries) => for pair in entries.values() { check_value(pool, pair.value) }
  }

  Ok()
}

## Decode `data` as message type `name`.
export pure decode(
  pool: schema.Pool,
  name: Str,
  data: Bytes,
  limits: Limits = DEFAULT_LIMITS,
) -> Result[Message, TypedError] {
  merge(pool, empty(pool, name)?, data, limits:)
}

## Decode `data` into `start`: scalars replace, messages merge, repeated
## fields append and map entries replace by key.
export pure merge(
  pool: schema.Pool,
  start: Message,
  data: Bytes,
  limits: Limits = DEFAULT_LIMITS,
) -> Result[Message, TypedError] {
  fail .TooLarge(limit: limits.max_bytes) when data.len() > limits.max_bytes
  let out = read_body(pool, start, [data], 0, 0, limits)?.message
  check_required(pool, out)
  Ok(out)
}

# One scalar as a complete field.
pure write_scalar(pool: schema.Pool, field: schema.Field, value: message.Value) -> Result[Bytes, TypedError] {
  fail .OutOfRange(field: field.desc.name) when ! is_known_enum(pool, field, value)
  match message.encode_scalar(field.desc, value) {
    Ok(raw) => Ok(raw)
    Err(message.MessageError.Wire {..}) => Err(.OutOfRange(field: field.desc.name))
    Err(_) => Err(.TypeMismatch(field: field.desc.name))
  }
}

pure write_node(
  pool: schema.Pool,
  field: schema.Field,
  value: Value,
  depth: Int,
  limits: Limits,
) -> Result[Bytes, TypedError] {
  let number = field.desc.number
  if let Node(inner) = value {
    fail .TypeMismatch(field: field.desc.name) when inner.type_name != field.desc.type_name
    let body = write_body(pool, inner, depth + 1, limits)?
    if field.group {
      let open = number * 8 + 3
      return Ok(bytes.concat([lift(wire.encode_varint(0, open))?, body, lift(wire.encode_varint(0, open + 1))?]))
    }

    return Ok(lift(wire.encode_length_delimited(number, body))?)
  }

  Err(.TypeMismatch(field: field.desc.name))
}

pure write_single(
  pool: schema.Pool,
  field: schema.Field,
  value: Value,
  depth: Int,
  limits: Limits,
) -> Result[Bytes, TypedError] {
  return write_node(pool, field, value, depth, limits) when is_message(field)

  if let Scalar(item) = value { write_scalar(pool, field, item) } else { Err(.TypeMismatch(field: field.desc.name)) }
}

pure write_dict(
  pool: schema.Pool,
  field: schema.Field,
  entries: Map[Pair],
  depth: Int,
  limits: Limits,
) -> Result[Bytes, TypedError] {
  let own = type_of(pool, field.desc.type_name)?
  # An entry is a message of its own when read back.
  fail .TooDeep(limit: limits.max_depth) when depth >= limits.max_depth and ! entries.is_empty()
  let out: List[Bytes] = collect {
    for {key, value: pair} in entries {
      # A key in another form would stand beside the same key as decoded.
      let kept = stored_scalar(own.fields[1], pair.key)
      fail .TypeMismatch(field: field.desc.name) when key != key_text(pair.key) or key != key_text(kept)
      let head = write_scalar(pool, own.fields[1], pair.key)?
      let tail = write_single(pool, own.fields[2], pair.value, depth + 1, limits)?
      yield lift(wire.encode_length_delimited(field.desc.number, bytes.concat([head, tail])))?
    }
  }

  Ok(bytes.concat(out))
}

pure write_field(
  pool: schema.Pool,
  field: schema.Field,
  value: Value,
  depth: Int,
  limits: Limits,
) -> Result[Bytes, TypedError] {
  match value {
    Items(items) => {
      fail .TypeMismatch(field: field.desc.name) when ! field.desc.repeated or field.map
      let parts = [write_single(pool, field, item, depth, limits)? for item in items]
      return Ok(bytes.concat(parts)) when ! field.desc.packed or items.is_empty()

      let head = lift(wire.encode_tag(field.desc.number, wire_of(field)))?.len()
      let body = bytes.concat([part.slice(head, part.len() - head) for part in parts])
      Ok(lift(wire.encode_length_delimited(field.desc.number, body))?)
    }
    Dict(entries) => {
      fail .TypeMismatch(field: field.desc.name) when ! field.map
      write_dict(pool, field, entries, depth, limits)
    }
    else => {
      fail .TypeMismatch(field: field.desc.name) when field.desc.repeated
      write_single(pool, field, value, depth, limits)
    }
  }
}

pure write_body(pool: schema.Pool, item: Message, depth: Int, limits: Limits) -> Result[Bytes, TypedError] {
  fail .TooDeep(limit: limits.max_depth) when depth > limits.max_depth
  let own = type_of(pool, item.type_name)?
  var used: Map[Int, Bool] = {}
  let out: List[Bytes] = collect {
    for {key, value} in item.fields {
      guard let field = own.fields.get(key) else { fail .UnknownField(name: f"{own.name}.{key}") }
      if let index = field.oneof {
        fail .TypeMismatch(field: own.oneofs[index].name) when used.get(index) is Ok(_)
        used[index] = true
      }

      let raw = write_field(pool, field, value, depth, limits)?
      if let Scalar(scalar) = value {
        continue when ! field.presence and is_zero(scalar)
      }

      yield raw
    }
  }

  let body = bytes.concat(out + item.unknown)
  fail .TooLarge(limit: limits.max_bytes) when body.len() > limits.max_bytes
  Ok(body)
}

## Encode a message: known fields by ascending number, map entries by key
## text, then unknown fields as they arrived. Equal messages give equal
## bytes here, but other protobuf runtimes may order fields differently.
export pure encode(pool: schema.Pool, item: Message, limits: Limits = DEFAULT_LIMITS) -> Result[Bytes, TypedError] {
  check_required(pool, item)
  write_body(pool, item, 0, limits)
}

pure field_named(pool: schema.Pool, item: Message, name: Str) -> Result[schema.Field, TypedError] {
  let own = type_of(pool, item.type_name)?
  guard let number = own.numbers.get(name) else { fail .UnknownField(name: f"{own.name}.{name}") }
  Ok(own.fields[number])
}

# The value in the form that decoding gives: an unsigned field holds words
# and a binary32 field the rounded number.
pure stored_scalar(field: schema.Field, value: message.Value) -> message.Value {
  match value {
    message.Number(n) => {
      let is_unsigned = field.desc.kind is (.UInt32 | .UInt64 | .Fixed32 | .Fixed64)
      return .Unsigned(n.word_shr(32), n.word_and(4294967295)) when is_unsigned and n >= 0
      return .EnumValue(n) when field.desc.kind == .EnumKind
    }
    message.Real(f) => {
      if field.desc.kind == .F32 {
        if let Ok(raw) = bytes.pack_float(f, "binary32", "little") {
          return .Real(bytes.unpack_float(raw, 0, "binary32", "little") ?? f)
        }
      }
    }
    else => ()
  }

  value
}

pure stored(pool: schema.Pool, field: schema.Field, value: Value) -> Result[Value, TypedError] {
  match value {
    Scalar(item) => Ok(Scalar(stored_scalar(field, item)))
    Items(items) => {
      let kept: List[Value] = [stored(pool, field, item)? for item in items]
      Ok(Items(kept))
    }
    Dict(entries) => {
      fail .TypeMismatch(field: field.desc.name) when ! field.map
      let own = type_of(pool, field.desc.type_name)?
      var kept: Map[Pair] = {}
      for {key, value: pair} in entries {
        let item = stored_scalar(own.fields[1], pair.key)
        let text = key_text(item)
        # Two forms of one key leave no telling which entry is meant.
        fail .TypeMismatch(field: field.desc.name) when key != key_text(pair.key) or text in kept
        kept[text] = Pair(key: item, value: stored(pool, own.fields[2], pair.value)?)
      }

      Ok(Dict(kept))
    }
    Node(_) => Ok(value)
  }
}

## Set field `name`, checking its type and range and clearing the rest of
## its oneof. Zero removes a field without presence, and so does an empty
## list or map. The value is kept in the form that `decode` gives, so an
## unsigned number becomes `Unsigned` and a binary32 field is rounded.
export pure with_field(pool: schema.Pool, item: Message, name: Str, value: Value) -> Result[Message, TypedError] {
  let field = field_named(pool, item, name)?
  let kept = stored(pool, field, value)?
  let _ = write_field(pool, field, kept, 0, DEFAULT_LIMITS)?
  let is_absent = match kept {
    Scalar(scalar) => ! field.presence and ! field.required and is_zero(scalar),
    Items(items) => items.is_empty(),
    Dict(entries) => entries.is_empty(),
    Node(_) => false,
  }
  let own = type_of(pool, item.type_name)?
  var fields = item.fields
  for sibling in siblings(own, field) { fields = fields.remove(sibling) }
  if is_absent { fields = fields.remove(field.desc.number) } else { fields[field.desc.number] = kept }
  Ok(Message(type_name: item.type_name, fields:, unknown: item.unknown))
}

## The value of field `name`, or null when it is absent. Defaults are not
## filled in.
export pure get(pool: schema.Pool, item: Message, name: Str) -> Result[Value?, TypedError] {
  let field = field_named(pool, item, name)?
  if let Ok(value) = item.fields.get(field.desc.number) { Ok(value) } else { Ok(null) }
}

## A map value from its entries. A later entry replaces one with the same key.
export pure dict(pairs: List[Pair]) -> Value {
  var entries: Map[Pair] = {[key_text(pair.key)]: pair for pair in pairs}
  Dict(entries)
}
