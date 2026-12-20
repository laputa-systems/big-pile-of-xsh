##! Bounded FileDescriptorProto decoder for xgrpc.
##! Reads the file name (1), package (2), syntax (12), top-level
##! message_type (4) names and their field (2) definitions (name, number,
##! label, type, type_name) through the existing xgrpc.message schema
##! decoder. Only proto2/proto3 labels, empty or absent syntax are
##! accepted. Nested messages, nested enums, extensions, services,
##! dependencies, options, json_name, oneof, source info and Editions are
##! out of scope and rejected explicitly when present. Malformed wire
##! fields, empty or missing names, missing definition keys, invalid field
##! numbers (including the reserved 19000-19999 range), unknown labels/types
##! and bad enum values are errors rather than silent defaults.

use xgrpc.message

## Explicit syntax field values. Omission is represented by null.
export enum Syntax { Empty, Proto2, Proto3 }

## Why a descriptor could not be decoded.
export error DescriptorError =
  FileTooLarge |
  Message(error: message.MessageError) |
  UnsupportedField(scope: Str, number: Int) |
  MissingField(scope: Str, field: Str) |
  InvalidField(scope: Str, field: Str, value: Int) |
  UnsupportedSyntax(syntax: Str)

## Field label values from FieldDescriptorProto.Label (1=Optional,
## 2=Required, 3=Repeated).
export enum Label {
    Optional,
    Required,
    Repeated,
}

## Field type values from FieldDescriptorProto.Type. Names follow the
## descriptor.proto types adapted to avoid XSH builtin constructors:
## TYPE_DOUBLE -> Float64, TYPE_FLOAT -> Float32, TYPE_BOOL -> Boolean,
## TYPE_STRING -> StringType, TYPE_GROUP -> GroupType, TYPE_MESSAGE ->
## MessageType, TYPE_BYTES -> BytesType, TYPE_ENUM -> EnumType. All 18
## descriptor type tags are decoded as metadata; this does not add wire
## encoding support for group fields.
export enum FieldType {
    Float64,
    Float32,
    Int64,
    UInt64,
    Int32,
    Fixed64,
    Fixed32,
    Boolean,
    StringType,
    GroupType,
    MessageType,
    BytesType,
    UInt32,
    EnumType,
    Sfixed32,
    Sfixed64,
    Sint32,
    Sint64,
}

## One field definition from FieldDescriptorProto.
export type FieldDescriptor = {
  name: Str,
  number: Int,
  label: Label,
  type: FieldType,
  type_name: Str?,
}

## One top-level message definition from DescriptorProto.
export type MessageDescriptor = {
  name: Str,
  fields: List[FieldDescriptor],
}

## The decoded subset of FileDescriptorProto.
export type FileDescriptor = {
  name: Str,
  package: Str?,
  syntax: Syntax?,
  messages: List[MessageDescriptor],
}

pure file_schema() -> message.Schema {
  message.Schema(
    "FileDescriptorProto",
    [
      message.FieldDesc(1, "name", .StrKind),
      message.FieldDesc(2, "package", .StrKind),
      message.FieldDesc(number: 4, name: "message_type", kind: .Nested, repeated: true, type_name: "DescriptorProto"),
      message.FieldDesc(12, "syntax", .StrKind),
    ],
  )
}

pure message_schema() -> message.Schema {
  message.Schema(
    "DescriptorProto",
    [
      message.FieldDesc(1, "name", .StrKind),
      message.FieldDesc(number: 2, name: "field", kind: .Nested, repeated: true, type_name: "FieldDescriptorProto"),
    ],
  )
}

pure field_schema() -> message.Schema {
  message.Schema(
    "FieldDescriptorProto",
    [
      message.FieldDesc(1, "name", .StrKind),
      message.FieldDesc(3, "number", .Int32),
      message.FieldDesc(4, "label", .EnumKind),
      message.FieldDesc(5, "type", .EnumKind),
      message.FieldDesc(6, "type_name", .StrKind),
    ],
  )
}

pure lift_message(result: Result[message.Decoded, message.MessageError]) -> Result[message.Decoded, DescriptorError] {
  match result {
    Ok(value) => Ok(value)
    Err(error) => Err(.Message(error:))
  }
}

pure text_field(decoded: message.Decoded, name: Str) -> Str? {
  for entry in decoded.values {
    if entry.field.name == name {
      if let text = message.text_of(entry.value) {
        return text
      }
    }
  }

  null
}

pure int_field(decoded: message.Decoded, name: Str) -> Int? {
  for entry in decoded.values {
    if entry.field.name == name {
      if let value = message.int_of(entry.value) {
        return value
      }
    }
  }

  null
}

pure nested_payloads(decoded: message.Decoded, name: Str) -> List[Bytes] {
  let out: List[Bytes] = collect {
    for entry in decoded.values {
      if entry.field.name == name {
        if let payload = message.payload_of(entry.value) {
          yield payload
        }
      }
    }
  }
  out
}

pure required_text(decoded: message.Decoded, scope: Str, field: Str) -> Result[Str, DescriptorError] {
  if let text = text_field(decoded, field) {
    fail .MissingField(scope:, field:) when text == ""
    Ok(text)
  } else {
    Err(.MissingField(scope:, field:))
  }
}

pure required_int(decoded: message.Decoded, scope: Str, field: Str) -> Result[Int, DescriptorError] {
  if let value = int_field(decoded, field) {
    Ok(value)
  } else {
    Err(.MissingField(scope:, field:))
  }
}

pure label_from_value(value: Int) -> Result[Label, DescriptorError] {
  match value {
    1 => Ok(.Optional)
    2 => Ok(.Required)
    3 => Ok(.Repeated)
    else => Err(.InvalidField(scope: "FieldDescriptorProto", field: "label", value:))
  }
}

pure field_type_from_value(value: Int) -> Result[FieldType, DescriptorError] {
  match value {
    1 => Ok(.Float64)
    2 => Ok(.Float32)
    3 => Ok(.Int64)
    4 => Ok(.UInt64)
    5 => Ok(.Int32)
    6 => Ok(.Fixed64)
    7 => Ok(.Fixed32)
    8 => Ok(.Boolean)
    9 => Ok(.StringType)
    10 => Ok(.GroupType)
    11 => Ok(.MessageType)
    12 => Ok(.BytesType)
    13 => Ok(.UInt32)
    14 => Ok(.EnumType)
    15 => Ok(.Sfixed32)
    16 => Ok(.Sfixed64)
    17 => Ok(.Sint32)
    18 => Ok(.Sint64)
    else => Err(.InvalidField(scope: "FieldDescriptorProto", field: "type", value:))
  }
}

pure decode_field(payload: Bytes) -> Result[FieldDescriptor, DescriptorError] {
  let decoded = lift_message(message.decode(field_schema(), payload))?
  for field in decoded.unknown {
    fail .UnsupportedField(scope: "FieldDescriptorProto", number: field.number)
  }

  let name = required_text(decoded, "FieldDescriptorProto", "name")?
  let number = required_int(decoded, "FieldDescriptorProto", "number")?
  fail .InvalidField(scope: "FieldDescriptorProto", field: "number", value: number) when number < 1 or number > 536870911 or (number >= 19000 and number <= 19999)
  let label_value = required_int(decoded, "FieldDescriptorProto", "label")?
  let label = label_from_value(label_value)?
  let type_value = required_int(decoded, "FieldDescriptorProto", "type")?
  let kind = field_type_from_value(type_value)?
  let type_name = text_field(decoded, "type_name")
  Ok(FieldDescriptor(name:, number:, label:, type: kind, type_name:))
}

pure decode_message_type(payload: Bytes) -> Result[MessageDescriptor, DescriptorError] {
  let decoded = lift_message(message.decode(message_schema(), payload))?
  for field in decoded.unknown {
    fail .UnsupportedField(scope: "DescriptorProto", number: field.number)
  }

  let name = required_text(decoded, "DescriptorProto", "name")?
  let fields: List[FieldDescriptor] = [decode_field(p)? for p in nested_payloads(decoded, "field")]
  Ok(MessageDescriptor(name:, fields:))
}

## Decode a FileDescriptorProto of at most 64 KiB without resolving type names.
export pure decode_file(data: Bytes) -> Result[FileDescriptor, DescriptorError] {
  fail .FileTooLarge() when data.len() > 65536
  let decoded = lift_message(message.decode(file_schema(), data))?
  for field in decoded.unknown {
    fail .UnsupportedField(scope: "FileDescriptorProto", number: field.number)
  }

  let name = required_text(decoded, "FileDescriptorProto", "name")?
  let package = text_field(decoded, "package")
  var syntax: Syntax? = null
  if let value = text_field(decoded, "syntax") {
    match value {
      "" => syntax = Empty
      "proto2" => syntax = Proto2
      "proto3" => syntax = Proto3
      else => fail .UnsupportedSyntax(syntax: value)
    }
  }

  let messages: List[MessageDescriptor] = [decode_message_type(p)? for p in nested_payloads(decoded, "message_type")]
  Ok(FileDescriptor(name:, package:, syntax:, messages:))
}
