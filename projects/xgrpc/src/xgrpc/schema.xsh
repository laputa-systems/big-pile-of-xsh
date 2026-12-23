##! Message, enum and service types read from a FileDescriptorSet.
##! `load` takes the bytes that `protoc --include_imports
##! --descriptor_set_out` writes, resolves every type name and returns a
##! Pool for xgrpc.typed. Edition 2023 is the only edition it takes. Declared
##! extensions are not registered, so their values stay unknown fields.
##! PARITY.md lists the invalid sets that are not refused.

use xgrpc.message

## Why a descriptor set could not be loaded.
export error SchemaError =
  TooLarge(what: Str) |
  Malformed(error: message.MessageError) |
  Unsupported(scope: Str, detail: Str) |
  Invalid(scope: Str, detail: Str)

## One field. `presence` tells whether a zero value differs from an absent
## one. `oneof` is null outside a oneof. `group` marks the proto2 group
## encoding, `map` a repeated field whose type is a map entry. `json_name`
## is the name in JSON, as declared or made from the field's name.
export type Field = {
  desc: message.FieldDesc,
  json_name: Str,
  required: Bool,
  presence: Bool,
  group: Bool,
  map: Bool,
  oneof: Int?,
}

## One oneof with its member field numbers.
export type Oneof = {name: Str, members: List[Int]}

## One message type. `fields` is keyed by number and `numbers` by name.
## `json_numbers` has the JSON names, where the first of two fields keeps one
## that both have.
export type MessageType = {
  name: Str,
  fields: Map[Int, Field],
  numbers: Map[Int],
  json_numbers: Map[Int],
  oneofs: List[Oneof],
  map_entry: Bool,
  message_set: Bool,
}

## One enum type. A closed enum comes from a proto2 file
## or has the feature `enum_type = CLOSED`. `names` has the first name of each
## number and `numbers` the number of every name.
export type EnumType = {name: Str, closed: Bool, names: Map[Int, Str], numbers: Map[Int]}

## One RPC method with resolved message type names.
export type Method = {
  name: Str,
  input: Str,
  output: Str,
  client_streaming: Bool,
  server_streaming: Bool,
}

## One service in declaration order.
export type Service = {name: Str, methods: List[Method]}

## Every type of a descriptor set, keyed by full name without a leading dot.
export type Pool = {
  messages: Map[MessageType],
  enums: Map[EnumType],
  services: Map[Service],
  has_required: Bool,
}

## The largest accepted descriptor set.
export const MAX_SET_BYTES = 1048576

# `names` has the full name of everything that is declared, and `budget` what
# is left for the names after these.
type Types = {messages: List[MessageType], enums: List[EnumType], names: List[Str], budget: Int}

const MAX_TYPES = 4096
const MAX_NESTING = 32

# Every declaration repeats the name of the scope around it, so a long name
# with many fields takes far more memory than its descriptor. This bounds the
# bytes that are repeated in a whole set.
const MAX_SCOPE_BYTES = 8388608

const IDENTIFIER = rx"\A[A-Za-z_][A-Za-z0-9_]*\z"

# Numbers `start` to `end` - 1 of a message.
type Span = {start: Int, end: Int}

# How fields and enums behave. An edition sets this with features of the file,
# which a field or an enum may override. The features read here are invalid in
# any other place. Proto2 and proto3 have fixed values.
type Features = {
  syntax: Syntax,
  field_presence: Presence,
  is_closed: Bool,
  is_packed: Bool,
  is_delimited: Bool,
}

enum Syntax { Proto2, Proto3, Edition }

enum Presence { Explicit, Implicit, Required }

const EDITION_2023 = 1000
const FIELD_FEATURES = ["field_presence", "repeated_field_encoding", "message_encoding"]

pure child(number: Int, name: Str, repeated = true) -> message.FieldDesc {
  message.FieldDesc(number:, name:, kind: .Nested, repeated:)
}

pure text(number: Int, name: Str, repeated = false) -> message.FieldDesc {
  message.FieldDesc(number:, name:, kind: .StrKind, repeated:)
}

pure integer(number: Int, name: Str) -> message.FieldDesc {
  message.FieldDesc(number:, name:, kind: .Int32)
}

pure flag(number: Int, name: Str) -> message.FieldDesc {
  message.FieldDesc(number:, name:, kind: .Boolean)
}

pure set_schema() -> message.Schema {
  message.Schema("FileDescriptorSet", [child(1, "file")])
}

pure file_schema() -> message.Schema {
  message.Schema(
    "FileDescriptorProto",
    [
      text(1, "name"),
      text(2, "package"),
      text(3, "dependency", repeated: true),
      child(4, "message_type"),
      child(5, "enum_type"),
      child(6, "service"),
      child(7, "extension"),
      child(8, "options", repeated: false),
      text(12, "syntax"),
      message.FieldDesc(14, "edition", .EnumKind),
    ],
  )
}

pure message_schema() -> message.Schema {
  message.Schema(
    "DescriptorProto",
    [
      text(1, "name"),
      child(2, "field"),
      child(3, "nested_type"),
      child(4, "enum_type"),
      child(5, "extension_range"),
      child(6, "extension"),
      child(7, "options", repeated: false),
      child(8, "oneof_decl"),
      child(9, "reserved_range"),
      text(10, "reserved_name", repeated: true),
    ],
  )
}

pure message_options_schema() -> message.Schema {
  message.Schema(
    "MessageOptions",
    [flag(1, "message_set_wire_format"), flag(7, "map_entry"), child(12, "features", repeated: false)],
  )
}

# ExtensionRange and ReservedRange.
pure range_schema() -> message.Schema {
  message.Schema("Range", [integer(1, "start"), integer(2, "end")])
}

pure oneof_schema() -> message.Schema {
  message.Schema("OneofDescriptorProto", [text(1, "name"), child(2, "options", repeated: false)])
}

pure oneof_options_schema() -> message.Schema {
  message.Schema("OneofOptions", [child(1, "features", repeated: false)])
}

pure file_options_schema() -> message.Schema {
  message.Schema("FileOptions", [child(50, "features", repeated: false)])
}

pure features_schema() -> message.Schema {
  message.Schema(
    "FeatureSet",
    [
      integer(1, "field_presence"),
      integer(2, "enum_type"),
      integer(3, "repeated_field_encoding"),
      integer(5, "message_encoding"),
    ],
  )
}

pure field_schema() -> message.Schema {
  message.Schema(
    "FieldDescriptorProto",
    [
      text(1, "name"),
      integer(3, "number"),
      integer(4, "label"),
      integer(5, "type"),
      text(6, "type_name"),
      child(8, "options", repeated: false),
      integer(9, "oneof_index"),
      text(10, "json_name"),
      flag(17, "proto3_optional"),
    ],
  )
}

pure field_options_schema() -> message.Schema {
  message.Schema("FieldOptions", [flag(2, "packed"), child(21, "features", repeated: false)])
}

pure enum_schema() -> message.Schema {
  message.Schema("EnumDescriptorProto", [text(1, "name"), child(2, "value"), child(3, "options", repeated: false)])
}

pure enum_options_schema() -> message.Schema {
  message.Schema("EnumOptions", [flag(2, "allow_alias"), child(7, "features", repeated: false)])
}

pure enum_value_schema() -> message.Schema {
  message.Schema("EnumValueDescriptorProto", [text(1, "name"), integer(2, "number")])
}

pure service_schema() -> message.Schema {
  message.Schema("ServiceDescriptorProto", [text(1, "name"), child(2, "method")])
}

pure method_schema() -> message.Schema {
  message.Schema(
    "MethodDescriptorProto",
    [
      text(1, "name"),
      text(2, "input_type"),
      text(3, "output_type"),
      flag(5, "client_streaming"),
      flag(6, "server_streaming"),
    ],
  )
}

pure parse(schema: message.Schema, data: Bytes) -> Result[message.Decoded, SchemaError] {
  match message.decode(schema, data) {
    Ok(decoded) => Ok(decoded)
    Err(error) => Err(.Malformed(error:))
  }
}

pure value_of(decoded: message.Decoded, name: Str) -> message.Value? {
  for entry in decoded.values {
    return entry.value when entry.field.name == name
  }

  null
}

pure text_of(decoded: message.Decoded, name: Str) -> Str {
  if let value = value_of(decoded, name) { message.text_of(value) ?? "" } else { "" }
}

pure int_of(decoded: message.Decoded, name: Str) -> Int? {
  if let value = value_of(decoded, name) { message.int_of(value) } else { null }
}

pure flag_of(decoded: message.Decoded, name: Str) -> Bool? {
  if let value = value_of(decoded, name) {
    if let .Flag(set) = value { return set }
  }

  null
}

pure payload_of(decoded: message.Decoded, name: Str) -> Bytes? {
  if let value = value_of(decoded, name) { message.payload_of(value) } else { null }
}

pure payloads(decoded: message.Decoded, name: Str) -> List[Bytes] {
  let out: List[Bytes] = collect {
    for entry in decoded.values {
      if entry.field.name == name {
        if let payload = message.payload_of(entry.value) { yield payload }
      }
    }
  }

  out
}

pure texts(decoded: message.Decoded, name: Str) -> List[Str] {
  let out: List[Str] = collect {
    for entry in decoded.values {
      if entry.field.name == name {
        if let item = message.text_of(entry.value) { yield item }
      }
    }
  }

  out
}

# Take the bytes of a scope name that `count` declarations repeat.
pure spend(budget: Int, scope: Str, count: Int) -> Result[Int, SchemaError] {
  let left = budget - scope.byte_len() * count
  fail .TooLarge(what: "full names") when left < 0
  Ok(left)
}

pure named(decoded: message.Decoded, scope: Str) -> Result[Str, SchemaError] {
  let name = text_of(decoded, "name")
  fail .Invalid(scope:, detail: "missing name") when name == ""
  fail .Invalid(scope:, detail: "name is not an identifier") unless IDENTIFIER.matches(name)
  Ok(if scope == "" { name } else { f"{scope}.{name}" })
}

# Type names in a set that protoc wrote are absolute.
pure absolute(name: Str, scope: Str) -> Result[Str, SchemaError] {
  fail .Invalid(scope:, detail: f"relative type name '{name}'") unless name.starts_with(".")
  Ok(name.byte_slice(1))
}

pure kind_of(number: Int, scope: Str) -> Result[message.Kind, SchemaError] {
  match number {
    1 => Ok(.F64)
    2 => Ok(.F32)
    3 => Ok(.Int64)
    4 => Ok(.UInt64)
    5 => Ok(.Int32)
    6 => Ok(.Fixed64)
    7 => Ok(.Fixed32)
    8 => Ok(.Boolean)
    9 => Ok(.StrKind)
    10 => Ok(.Nested)
    11 => Ok(.Nested)
    12 => Ok(.BytesKind)
    13 => Ok(.UInt32)
    14 => Ok(.EnumKind)
    15 => Ok(.Sfixed32)
    16 => Ok(.Sfixed64)
    17 => Ok(.Sint32)
    18 => Ok(.Sint64)
    else => Err(.Invalid(scope:, detail: f"field type {number}"))
  }
}

# A feature with two values, numbered from one. `second` tells which holds.
pure choice(set: message.Decoded, name: Str, second: Bool, scope: Str) -> Result[Bool, SchemaError] {
  guard let number = int_of(set, name) else { return Ok(second) }
  fail .Invalid(scope:, detail: f"{name} {number}") unless number in [1, 2]
  Ok(number == 2)
}

# The features that `options` set, which must all be in `allowed`.
pure features_in(
  options: message.Decoded?,
  allowed: List[Str],
  syntax: Syntax,
  scope: Str,
) -> Result[message.Decoded?, SchemaError] {
  guard let found = options else { return Ok(null) }
  guard let body = payload_of(found, "features") else { return Ok(null) }
  fail .Invalid(scope:, detail: "features without an edition") when syntax != .Edition
  let set = parse(features_schema(), body)?
  for entry in set.values {
    fail .Invalid(scope:, detail: f"{entry.field.name} is not a feature of this") unless entry.field.name in allowed
  }

  Ok(set)
}

pure with_features(outer: Features, features: message.Decoded?, scope: Str) -> Result[Features, SchemaError] {
  guard let set = features else { return Ok(outer) }
  let presence = match int_of(set, "field_presence") {
    null => outer.field_presence,
    1 => .Explicit,
    2 => .Implicit,
    3 => .Required,
    else => { fail .Invalid(scope:, detail: "field_presence") },
  }
  Ok(
    {
      ...outer,
      field_presence: presence,
      is_closed: choice(set, "enum_type", outer.is_closed, scope)?,
      is_packed: ! choice(set, "repeated_field_encoding", ! outer.is_packed, scope)?,
      is_delimited: choice(set, "message_encoding", outer.is_delimited, scope)?,
    },
  )
}

pure options_of(raw: message.Decoded, schema: message.Schema) -> Result[message.Decoded?, SchemaError] {
  if let body = payload_of(raw, "options") { Ok(parse(schema, body)?) } else { Ok(null) }
}

## The JSON name that protoc makes from a field's name.
export pure lower_camel(name: Str) -> Str {
  let words = name.split("_")
  [words[0], @[capitalized(word) for word in words[1..]]].join("")
}

pure capitalized(word: Str) -> Str {
  if word == "" { "" } else { f"{word.byte_slice(0, 1).upper()}{word.byte_slice(1)}" }
}

pure is_packable(kind: message.Kind) -> Bool {
  match kind {
    message.StrKind | .BytesKind | .Nested => false
    else => true
  }
}

# Refuse a feature that is set on a field where it cannot have a meaning, as
# protoc does. The fields of a map entry have copies of the map field's
# features and are not checked.
pure check_features(
  set: message.Decoded,
  own: Features,
  kind: message.Kind,
  repeated: Bool,
  is_member: Bool,
  scope: Str,
) -> Result[Unit, SchemaError] {
  if int_of(set, "field_presence") != null {
    fail .Invalid(scope:, detail: "field_presence in a oneof") when is_member
    fail .Invalid(scope:, detail: "field_presence of a repeated field") when repeated
    fail .Invalid(scope:, detail: "implicit message") when kind == .Nested and own.field_presence == .Implicit
  }

  if int_of(set, "repeated_field_encoding") != null {
    fail .Invalid(scope:, detail: "repeated_field_encoding") when ! repeated or (own.is_packed and ! is_packable(kind))
  }

  fail .Invalid(scope:, detail: "message_encoding") when int_of(set, "message_encoding") != null and kind != .Nested
  Ok()
}

pure load_field(data: Bytes, scope: Str, outer: Features, oneofs: Int, in_entry: Bool) -> Result[Field, SchemaError] {
  let raw = parse(field_schema(), data)?
  let name = named(raw, "")?
  let path = f"{scope}.{name}"
  let number = int_of(raw, "number") ?? 0
  if number < 1 or number > 536870911 or (number >= 19000 and number <= 19999) {
    fail .Invalid(scope: path, detail: f"field number {number}")
  }

  let label = int_of(raw, "label") ?? 0
  fail .Invalid(scope: path, detail: f"label {label}") unless label in [1, 2, 3]
  fail .Invalid(scope: path, detail: "required label") when label == 2 and outer.syntax != .Proto2
  let type_number = int_of(raw, "type") ?? 0
  let kind = kind_of(type_number, path)?
  fail .Invalid(scope: path, detail: "group type") when type_number == 10 and outer.syntax != .Proto2
  let is_typed = kind == .Nested or kind == .EnumKind
  let target = text_of(raw, "type_name")
  fail .Invalid(scope: path, detail: "type name of a scalar") when ! is_typed and target != ""
  let type_name = if is_typed { absolute(target, path)? } else { "" }
  let oneof = int_of(raw, "oneof_index")
  if let index = oneof {
    fail .Invalid(scope: path, detail: f"oneof index {index}") when index < 0 or index >= oneofs or label != 1
  }

  let options = options_of(raw, field_options_schema())?
  let repeated = label == 3
  let features = features_in(options, FIELD_FEATURES, outer.syntax, path)?
  let own = with_features(outer, features, path)?
  if let set = features { check_features(set, own, kind, repeated, oneof != null, path) unless in_entry }

  if flag_of(raw, "proto3_optional") ?? false {
    fail .Invalid(scope: path, detail: "proto3_optional") when own.syntax != .Proto3 or label != 1
  }

  var packed = repeated and own.is_packed and is_packable(kind)
  if let found = options {
    if let asked = flag_of(found, "packed") {
      fail .Invalid(scope: path, detail: "packed in an edition") when own.syntax == .Edition
      fail .Invalid(scope: path, detail: "packed") when asked and ! (repeated and is_packable(kind))
      packed = asked
    }
  }

  let declared_name = text_of(raw, "json_name")
  let json_name = if declared_name == "" { lower_camel(name) } else { declared_name }
  let is_explicit = own.field_presence != .Implicit
  let presence = ! repeated and (is_explicit or oneof != null or kind == .Nested)
  Ok(
    Field(
      desc: message.FieldDesc(number:, name:, kind:, repeated:, packed:, type_name:),
      json_name:,
      required: label == 2 or (own.field_presence == .Required and ! repeated and oneof == null),
      presence:,
      group: type_number == 10 or (own.is_delimited and kind == .Nested),
      map: false,
      oneof:,
    ),
  )
}

# Ranges must be disjoint and hold no field.
pure check_ranges(raw: message.Decoded, name: Str, numbers: List[Int], message_set: Bool) -> Result[Unit, SchemaError] {
  let bodies = payloads(raw, "extension_range") + payloads(raw, "reserved_range")
  return when bodies.is_empty()
  var spans = [Span(start: number, end: number + 1) for number in numbers]
  for body in bodies {
    let bounds = parse(range_schema(), body)?
    spans += [Span(start: int_of(bounds, "start") ?? 0, end: int_of(bounds, "end") ?? 0)]
  }

  var free = 1
  for {start, end} in spans |> sort-by .start {
    fail .Invalid(scope: name, detail: f"range from {start} to {end}") when start < free or end <= start
    free = end
  }

  # MessageSet type numbers are larger than field numbers.
  fail .Invalid(scope: name, detail: f"range to {free}") when free > 536870912 and ! message_set
  Ok()
}

pure load_message(data: Bytes, scope: Str, outer: Features, depth: Int, budget: Int) -> Result[Types, SchemaError] {
  fail .TooLarge(what: "message nesting") when depth > MAX_NESTING
  let raw = parse(message_schema(), data)?
  let name = named(raw, scope)?
  let options = options_of(raw, message_options_schema())?
  let _ = features_in(options, [], outer.syntax, name)?
  let map_entry = if let found = options { flag_of(found, "map_entry") ?? false } else { false }
  let message_set = if let found = options { flag_of(found, "message_set_wire_format") ?? false } else { false }
  let oneof_names: List[Str] = collect {
    for item in payloads(raw, "oneof_decl") {
      let oneof = parse(oneof_schema(), item)?
      let _ = features_in(options_of(oneof, oneof_options_schema())?, [], outer.syntax, name)?
      yield named(oneof, "")?
    }
  }

  let bodies = payloads(raw, "field")
  let extensions = payloads(raw, "extension")
  var left = spend(budget, name, 1 + bodies.len() + oneof_names.len() + extensions.len())?
  # An entry is written with a length, and so is a message inside it.
  let around = if map_entry { {...outer, is_delimited: false} } else { outer }
  var members: List[List[Int]] = [[] for _ in oneof_names]
  var fields: Map[Int, Field] = {}
  var numbers: Map[Int] = {}
  var json_numbers: Map[Int] = {}
  var previous: Int? = null
  for item in bodies {
    let field = load_field(item, name, around, oneof_names.len(), map_entry)?
    let number = field.desc.number
    if fields.get(number) is Ok(_) or numbers.get(field.desc.name) is Ok(_) {
      fail .Invalid(scope: name, detail: f"duplicate field {field.desc.name} = {number}")
    }

    fields[number] = field
    numbers[field.desc.name] = number
    if field.json_name not in json_numbers { json_numbers[field.json_name] = number }

    if let index = field.oneof {
      fail .Invalid(scope: name, detail: "oneof with a gap") when ! members[index].is_empty() and previous != index
      members[index] += [number]
    }

    previous = field.oneof
  }

  for reserved in texts(raw, "reserved_name") {
    fail .Invalid(scope: name, detail: f"reserved name {reserved}") when reserved in numbers
  }

  check_ranges(raw, name, fields.keys(), message_set)
  if outer.syntax == .Proto3 {
    fail .Invalid(scope: name, detail: "extension range in proto3") unless payloads(raw, "extension_range").is_empty()
  }

  let oneofs: List[Oneof] = [Oneof(oneof_names[i], members[i]) for i in range(oneof_names.len())]
  for oneof in oneofs {
    fail .Invalid(scope: name, detail: f"oneof {oneof.name} without fields") when oneof.members.is_empty()
  }

  var messages = [MessageType(name:, fields:, numbers:, json_numbers:, oneofs:, map_entry:, message_set:)]
  var enums: List[EnumType] = []
  var names = [name, @[f"{name}.{key}" for key in numbers.keys() + oneof_names]]
  for item in extensions { names += [named(parse(field_schema(), item)?, name)?] }

  for item in payloads(raw, "enum_type") {
    let inner = load_enum(item, name, outer, left)?
    enums += inner.enums
    names += inner.names
    left = inner.budget
  }

  for item in payloads(raw, "nested_type") {
    let inner = load_message(item, name, outer, depth + 1, left)?
    messages += inner.messages
    enums += inner.enums
    names += inner.names
    left = inner.budget
  }

  Ok(Types(messages:, enums:, names:, budget: left))
}

pure load_enum(data: Bytes, scope: Str, outer: Features, budget: Int) -> Result[Types, SchemaError] {
  let raw = parse(enum_schema(), data)?
  let name = named(raw, scope)?
  let options = options_of(raw, enum_options_schema())?
  let is_closed = with_features(outer, features_in(options, ["enum_type"], outer.syntax, name)?, name)?.is_closed
  let allow_alias = if let found = options { flag_of(found, "allow_alias") ?? false } else { false }

  let bodies = payloads(raw, "value")
  let left = spend(budget, scope, 1 + bodies.len())?
  var values: Map[Int, Str] = {}
  var numbers: Map[Int] = {}
  # The names of values belong to the scope around the enum.
  var names = [name]
  for item in bodies {
    let value = parse(enum_value_schema(), item)?
    let number = int_of(value, "number") ?? 0
    fail .Invalid(scope: name, detail: "first value is not zero") when ! is_closed and values.is_empty() and number != 0
    fail .Invalid(scope: name, detail: f"alias of {number}") when number in values and ! allow_alias
    # An alias keeps the first name.
    if number not in values { values[number] = named(value, "")? }

    numbers[named(value, "")?] = number
    names += [named(value, scope)?]
  }

  fail .Invalid(scope: name, detail: "enum without values") when values.is_empty()
  Ok(Types(messages: [], enums: [EnumType(name:, closed: is_closed, names: values, numbers:)], names:, budget: left))
}

pure load_service(data: Bytes, scope: Str, budget: Int) -> Result[Service, SchemaError] {
  let raw = parse(service_schema(), data)?
  let name = named(raw, scope)?
  let bodies = payloads(raw, "method")
  let _ = spend(budget, name, bodies.len())?
  let methods: List[Method] = collect {
    for item in bodies {
      let method = parse(method_schema(), item)?
      let path = named(method, name)?
      yield Method(
        name: text_of(method, "name"),
        input: absolute(text_of(method, "input_type"), path)?,
        output: absolute(text_of(method, "output_type"), path)?,
        client_streaming: flag_of(method, "client_streaming") ?? false,
        server_streaming: flag_of(method, "server_streaming") ?? false,
      )
    }
  }

  Ok(Service(name:, methods:))
}

# The name that protoc gives to the entry type of a map field.
pure entry_name(field: Str) -> Str {
  let words = [capitalized(word) for word in field.split("_")]
  f"{words.join("")}Entry"
}

pure is_map_entry(entry: MessageType) -> Bool {
  return false when entry.fields.len() != 2 or ! entry.oneofs.is_empty()

  if let Ok(key) = entry.fields.get(1) {
    if let Ok(value) = entry.fields.get(2) {
      let key_ok = ! (key.desc.kind is (.F32 | .F64 | .BytesKind | .EnumKind | .Nested))
      let names_ok = key.desc.name == "key" and value.desc.name == "value"
      let labels_ok = ! (key.desc.repeated or key.required or value.desc.repeated or value.required)
      return key_ok and names_ok and labels_ok and ! value.group
    }
  }

  false
}

# Check a field's type name and mark map fields. `open_only` is for proto3.
pure resolve(field: Field, scope: Str, pool: Pool, open_only: Bool) -> Result[Field, SchemaError] {
  let name = field.desc.type_name
  let path = f"{scope}.{field.desc.name}"
  if field.desc.kind == .EnumKind {
    guard let target = pool.enums.get(name) else {
      fail .Invalid(scope: path, detail: f"no enum {name}")
    }

    # An implicit field cannot tell zero from a number that the enum lacks.
    let is_implicit = ! field.presence and ! field.desc.repeated
    fail .Invalid(scope: path, detail: f"closed enum {name}") when target.closed and (open_only or is_implicit)
  } else if field.desc.kind == .Nested {
    guard let target = pool.messages.get(name) else {
      fail .Invalid(scope: path, detail: f"no message {name}")
    }

    if target.map_entry {
      let is_own = name == f"{scope}.{entry_name(field.desc.name)}"
      fail .Invalid(scope: path, detail: "map entry") unless is_own and field.desc.repeated and is_map_entry(target)
      if let Ok(found) = pool.enums.get(target.fields[2].desc.type_name) {
        fail .Invalid(scope: path, detail: "map enum without zero") when found.names.get(0) is Err(_)
      }

      return Ok({...field, map: true, group: false})
    }
  }

  Ok(field)
}

pure file_features(file: message.Decoded, path: Str) -> Result[Features, SchemaError] {
  let syntax = text_of(file, "syntax")
  let edition = int_of(file, "edition")
  let base: Features = match syntax {
    "" | "proto2" => Features(.Proto2, .Explicit, is_closed: true, is_packed: false, is_delimited: false),
    "proto3" => Features(.Proto3, .Implicit, is_closed: false, is_packed: true, is_delimited: false),
    "editions" => Features(.Edition, .Explicit, is_closed: false, is_packed: true, is_delimited: false),
    else => { fail .Unsupported(scope: path, detail: f"syntax '{syntax}'") },
  }
  let wanted = if base.syntax == .Edition { EDITION_2023 } else { null }
  fail .Unsupported(scope: path, detail: f"edition {edition ?? 0}") when edition != wanted
  let features = features_in(
    options_of(file, file_options_schema())?,
    [@FIELD_FEATURES, "enum_type"],
    base.syntax,
    path,
  )?
  let own = with_features(base, features, path)?
  fail .Invalid(scope: path, detail: "required by default") when own.field_presence == .Required
  Ok(own)
}

# A package and those around it.
pure package_names(package: Str) -> Result[List[Str], SchemaError] {
  var name = ""
  let out: List[Str] = collect {
    for part in package.split(".") {
      fail .Invalid(scope: package, detail: "package") unless IDENTIFIER.matches(part)
      name = if name == "" { part } else { f"{name}.{part}" }
      yield name
    }
  }

  Ok(out)
}

## Load a FileDescriptorSet of at most 1 MiB and 4096 types.
export pure load(data: Bytes) -> Result[Pool, SchemaError] {
  fail .TooLarge(what: "descriptor set") when data.len() > MAX_SET_BYTES
  var messages: Map[MessageType] = {}
  var enums: Map[EnumType] = {}
  var services: Map[Service] = {}
  var declared: Set[Str] = set.empty()
  var packages: Set[Str] = set.empty()
  var files: Set[Str] = set.empty()
  var imports: List[Str] = []
  var proto3: Set[Str] = set.empty()
  var budget = MAX_SCOPE_BYTES
  for item in payloads(parse(set_schema(), data)?, "file") {
    let file = parse(file_schema(), item)?
    let path = text_of(file, "name")
    fail .Invalid(scope: "", detail: "file without a name") when path == ""
    fail .Invalid(scope: path, detail: "duplicate file") when path in files
    files = files.add(path)
    imports += texts(file, "dependency")
    let scope = file_features(file, path)?
    let package = text_of(file, "package")
    if package != "" and package not in packages {
      budget = spend(budget, package, package.split(".").len())?
      for name in package_names(package)? {
        fail .Invalid(scope: path, detail: f"package {name} is declared") when name in declared
        packages = packages.add(name)
      }
    }

    var names: List[Str] = []
    for body in payloads(file, "message_type") {
      let inner = load_message(body, package, scope, 1, budget)?
      budget = inner.budget
      for entry in inner.messages {
        messages[entry.name] = entry
        if scope.syntax == .Proto3 { proto3 = proto3.add(entry.name) }
      }

      for entry in inner.enums { enums[entry.name] = entry }
      names += inner.names
    }

    for body in payloads(file, "enum_type") {
      let inner = load_enum(body, package, scope, budget)?
      budget = inner.budget
      for entry in inner.enums { enums[entry.name] = entry }
      names += inner.names
    }

    for body in payloads(file, "service") {
      let service = load_service(body, package, budget)?
      budget = spend(budget, service.name, 1 + service.methods.len())?
      services[service.name] = service
      names += [service.name, @[f"{service.name}.{method.name}" for method in service.methods]]
    }

    for body in payloads(file, "extension") {
      budget = spend(budget, package, 1)?
      names += [named(parse(field_schema(), body)?, package)?]
    }

    for name in names {
      fail .Invalid(scope: path, detail: f"duplicate {name}") when name in declared or name in packages
      declared = declared.add(name)
    }

    fail .TooLarge(what: "type count") when messages.len() + enums.len() + services.len() > MAX_TYPES
  }

  for path in imports {
    fail .Invalid(scope: path, detail: "imported file is not in the set") unless path in files
  }

  let pool = Pool(messages:, enums:, services:, has_required: false)
  var has_required = false
  for {key, value} in pool.messages {
    var fields: Map[Int, Field] = {}
    for {key: number, value: field} in value.fields {
      fields[number] = resolve(field, key, pool, key in proto3)?
      has_required = has_required or field.required
    }

    messages[key] = {...value, fields: fields}
  }

  for service in services.values() {
    for method in service.methods {
      for name in [method.input, method.output] {
        let known = messages.get(name) is Ok(_)
        fail .Invalid(scope: f"{service.name}.{method.name}", detail: f"no message {name}") unless known
      }
    }
  }

  Ok(Pool(messages:, enums:, services:, has_required:))
}
