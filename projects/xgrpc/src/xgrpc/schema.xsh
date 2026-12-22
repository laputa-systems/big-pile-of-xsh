##! Message, enum and service types read from a FileDescriptorSet.
##! `load` takes the bytes that `protoc --include_imports
##! --descriptor_set_out` writes, resolves every type name and returns a
##! Pool for xgrpc.typed. Edition 2023 is the only edition it takes. Declared
##! extensions are not registered, so their values stay unknown fields.

use xgrpc.message

## Why a descriptor set could not be loaded.
export error SchemaError =
  TooLarge(what: Str) |
  Malformed(error: message.MessageError) |
  Unsupported(scope: Str, detail: Str) |
  Invalid(scope: Str, detail: Str)

## One field. `presence` tells whether a zero value differs from an absent
## one. `oneof` is null outside a oneof. `group` marks the proto2 group
## encoding, `map` a repeated field whose type is a map entry.
export type Field = {
  desc: message.FieldDesc,
  required: Bool,
  presence: Bool,
  group: Bool,
  map: Bool,
  oneof: Int?,
}

## One oneof with its member field numbers.
export type Oneof = {name: Str, members: List[Int]}

## One message type. `fields` is keyed by number and `numbers` by name.
export type MessageType = {
  name: Str,
  fields: Map[Int, Field],
  numbers: Map[Int],
  oneofs: List[Oneof],
  map_entry: Bool,
  message_set: Bool,
}

## One enum type. A closed enum comes from a proto2 file
## or has the feature `enum_type = CLOSED`.
export type EnumType = {name: Str, closed: Bool, names: Map[Int, Str]}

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

# `names` has the full name of everything that is declared.
type Types = {messages: List[MessageType], enums: List[EnumType], names: List[Str]}

const MAX_TYPES = 4096
const MAX_NESTING = 32

# How fields and enums behave. An edition sets this with features of the file,
# which a field or an enum may override. protoc allows the features read here
# in no other place. Proto2 and proto3 have fixed values.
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
      child(4, "message_type"),
      child(5, "enum_type"),
      child(6, "service"),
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
      child(7, "options", repeated: false),
      child(8, "oneof_decl"),
    ],
  )
}

pure message_options_schema() -> message.Schema {
  message.Schema("MessageOptions", [flag(1, "message_set_wire_format"), flag(7, "map_entry")])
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

pure named(decoded: message.Decoded, scope: Str) -> Result[Str, SchemaError] {
  let name = text_of(decoded, "name")
  fail .Invalid(scope:, detail: "missing name") when name == ""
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

# The features of a scope whose options are `options`, inside one with `outer`.
pure features_of(outer: Features, options: message.Decoded?, scope: Str) -> Result[Features, SchemaError] {
  guard let found = options else { return Ok(outer) }
  guard let body = payload_of(found, "features") else { return Ok(outer) }
  fail .Invalid(scope:, detail: "features without an edition") when outer.syntax != .Edition
  let set = parse(features_schema(), body)?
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

pure is_packable(kind: message.Kind) -> Bool {
  match kind {
    message.StrKind | .BytesKind | .Nested => false
    else => true
  }
}

pure load_field(data: Bytes, scope: Str, outer: Features, oneofs: Int) -> Result[Field, SchemaError] {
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
  let type_name = if is_typed { text_of(raw, "type_name") |> absolute(_, path)? } else { "" }
  let oneof = int_of(raw, "oneof_index")
  if let index = oneof {
    fail .Invalid(scope: path, detail: f"oneof index {index}") when index < 0 or index >= oneofs or label != 1
  }

  let options = options_of(raw, field_options_schema())?
  let own = features_of(outer, options, path)?
  let repeated = label == 3
  var packed = repeated and own.is_packed and is_packable(kind)
  if let found = options {
    if let asked = flag_of(found, "packed") {
      fail .Invalid(scope: path, detail: "packed in an edition") when own.syntax == .Edition
      fail .Invalid(scope: path, detail: "packed") when asked and ! (repeated and is_packable(kind))
      packed = asked
    }
  }

  let is_explicit = own.field_presence != .Implicit
  let presence = ! repeated and (is_explicit or oneof != null or kind == .Nested)
  Ok(
    Field(
      desc: message.FieldDesc(number:, name:, kind:, repeated:, packed:, type_name:),
      required: label == 2 or (own.field_presence == .Required and ! repeated and oneof == null),
      presence:,
      group: type_number == 10 or (own.is_delimited and kind == .Nested),
      map: false,
      oneof:,
    ),
  )
}

pure load_message(data: Bytes, scope: Str, outer: Features, depth: Int) -> Result[Types, SchemaError] {
  fail .TooLarge(what: "message nesting") when depth > MAX_NESTING
  let raw = parse(message_schema(), data)?
  let name = named(raw, scope)?
  let options = options_of(raw, message_options_schema())?
  let map_entry = if let found = options { flag_of(found, "map_entry") ?? false } else { false }
  let message_set = if let found = options { flag_of(found, "message_set_wire_format") ?? false } else { false }
  let oneof_names = [named(parse(enum_schema(), item)?, "")? for item in payloads(raw, "oneof_decl")]
  # An entry is written with a length, and so is a message inside it.
  let around = if map_entry { {...outer, is_delimited: false} } else { outer }
  var members: List[List[Int]] = [[] for _ in oneof_names]
  var fields: Map[Int, Field] = {}
  var numbers: Map[Int] = {}
  for item in payloads(raw, "field") {
    let field = load_field(item, name, around, oneof_names.len())?
    let number = field.desc.number
    if fields.get(number) is Ok(_) or numbers.get(field.desc.name) is Ok(_) {
      fail .Invalid(scope: name, detail: f"duplicate field {field.desc.name} = {number}")
    }

    fields[number] = field
    numbers[field.desc.name] = number
    if let index = field.oneof { members[index] += [number] }
  }

  let oneofs: List[Oneof] = [Oneof(oneof_names[i], members[i]) for i in range(oneof_names.len())]
  for oneof in oneofs {
    fail .Invalid(scope: name, detail: f"oneof {oneof.name} without fields") when oneof.members.is_empty()
  }

  var messages = [MessageType(name:, fields:, numbers:, oneofs:, map_entry:, message_set:)]
  var enums: List[EnumType] = []
  var names = [name, @[f"{name}.{key}" for key in numbers.keys() + oneof_names]]
  for item in payloads(raw, "enum_type") {
    let inner = load_enum(item, name, outer)?
    enums += inner.enums
    names += inner.names
  }

  for item in payloads(raw, "nested_type") {
    let inner = load_message(item, name, outer, depth + 1)?
    messages += inner.messages
    enums += inner.enums
    names += inner.names
  }

  Ok(Types(messages:, enums:, names:))
}

pure load_enum(data: Bytes, scope: Str, outer: Features) -> Result[Types, SchemaError] {
  let raw = parse(enum_schema(), data)?
  let name = named(raw, scope)?
  let options = options_of(raw, enum_options_schema())?
  let is_closed = features_of(outer, options, name)?.is_closed
  let allow_alias = if let found = options { flag_of(found, "allow_alias") ?? false } else { false }

  var values: Map[Int, Str] = {}
  # The names of values belong to the scope around the enum.
  var names = [name]
  for item in payloads(raw, "value") {
    let value = parse(enum_value_schema(), item)?
    let number = int_of(value, "number") ?? 0
    fail .Invalid(scope: name, detail: "first value is not zero") when ! is_closed and values.is_empty() and number != 0
    fail .Invalid(scope: name, detail: f"alias of {number}") when number in values and ! allow_alias
    # An alias keeps the first name.
    if number not in values { values[number] = named(value, "")? }

    names += [named(value, scope)?]
  }

  fail .Invalid(scope: name, detail: "enum without values") when values.is_empty()
  Ok(Types(messages: [], enums: [EnumType(name:, closed: is_closed, names: values)], names:))
}

pure load_service(data: Bytes, scope: Str) -> Result[Service, SchemaError] {
  let raw = parse(service_schema(), data)?
  let name = named(raw, scope)?
  let methods: List[Method] = collect {
    for item in payloads(raw, "method") {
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

pure is_map_entry(entry: MessageType) -> Bool {
  return false when entry.fields.len() != 2

  if let Ok(key) = entry.fields.get(1) {
    if let Ok(value) = entry.fields.get(2) {
      let key_ok = ! (key.desc.kind is (.F32 | .F64 | .BytesKind | .EnumKind | .Nested))
      return key_ok and ! key.desc.repeated and ! value.desc.repeated and ! value.group
    }
  }

  false
}

# Check a field's type name and mark map fields.
pure resolve(field: Field, scope: Str, pool: Pool) -> Result[Field, SchemaError] {
  let name = field.desc.type_name
  let path = f"{scope}.{field.desc.name}"
  if field.desc.kind == .EnumKind {
    fail .Invalid(scope: path, detail: f"no enum {name}") when pool.enums.get(name) is Err(_)
  } else if field.desc.kind == .Nested {
    guard let target = pool.messages.get(name) else {
      fail .Invalid(scope: path, detail: f"no message {name}")
    }

    if target.map_entry {
      fail .Invalid(scope: path, detail: "map entry") unless field.desc.repeated and is_map_entry(target)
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
  let own = features_of(base, options_of(file, file_options_schema())?, path)?
  fail .Invalid(scope: path, detail: "required by default") when own.field_presence == .Required
  Ok(own)
}

## Load a FileDescriptorSet of at most 1 MiB and 4096 types.
export pure load(data: Bytes) -> Result[Pool, SchemaError] {
  fail .TooLarge(what: "descriptor set") when data.len() > MAX_SET_BYTES
  var messages: Map[MessageType] = {}
  var enums: Map[EnumType] = {}
  var services: Map[Service] = {}
  var declared: Set[Str] = set.empty()
  for item in payloads(parse(set_schema(), data)?, "file") {
    let file = parse(file_schema(), item)?
    let path = named(file, "")?
    let scope = file_features(file, path)?
    let package = text_of(file, "package")
    var names: List[Str] = []
    for body in payloads(file, "message_type") {
      let inner = load_message(body, package, scope, 1)?
      for entry in inner.messages { messages[entry.name] = entry }
      for entry in inner.enums { enums[entry.name] = entry }
      names += inner.names
    }

    for body in payloads(file, "enum_type") {
      let inner = load_enum(body, package, scope)?
      for entry in inner.enums { enums[entry.name] = entry }
      names += inner.names
    }

    for body in payloads(file, "service") {
      let service = load_service(body, package)?
      services[service.name] = service
      names += [service.name, @[f"{service.name}.{method.name}" for method in service.methods]]
    }

    for name in names {
      fail .Invalid(scope: path, detail: f"duplicate {name}") when name in declared
      declared = declared.add(name)
    }

    fail .TooLarge(what: "type count") when messages.len() + enums.len() + services.len() > MAX_TYPES
  }

  let pool = Pool(messages:, enums:, services:, has_required: false)
  var has_required = false
  for {key, value} in pool.messages {
    var fields: Map[Int, Field] = {}
    for {key: number, value: field} in value.fields {
      fields[number] = resolve(field, key, pool)?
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
