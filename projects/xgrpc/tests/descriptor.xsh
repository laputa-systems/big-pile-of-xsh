##! Bounded FileDescriptorProto decoder: Go descriptorpb goldens and
##! malformed/unsupported field rejection.

use bytes
use xgrpc.descriptor
use xgrpc.wire

## The Go oracle constants are printed as hex in
## dev/oracle/descriptor_golden_test.go. Byte arrays below are the same
## bytes so the native decoder consumes the exact generated encoding.
pure golden_bytes() -> Bytes {
  bytes.from_ints(
    [
      10,
      23,
      100,
      101,
      115,
      99,
      114,
      105,
      112,
      116,
      111,
      114,
      95,
      103,
      111,
      108,
      100,
      101,
      110,
      46,
      112,
      114,
      111,
      116,
      111,
      18,
      13,
      111,
      114,
      97,
      99,
      108,
      101,
      46,
      103,
      111,
      108,
      100,
      101,
      110,
      34,
      70,
      10,
      5,
      79,
      117,
      116,
      101,
      114,
      18,
      10,
      10,
      2,
      105,
      100,
      24,
      1,
      32,
      1,
      40,
      5,
      18,
      12,
      10,
      4,
      116,
      97,
      103,
      115,
      24,
      2,
      32,
      3,
      40,
      9,
      18,
      35,
      10,
      5,
      99,
      104,
      105,
      108,
      100,
      24,
      3,
      32,
      1,
      40,
      11,
      50,
      20,
      46,
      111,
      114,
      97,
      99,
      108,
      101,
      46,
      103,
      111,
      108,
      100,
      101,
      110,
      46,
      67,
      104,
      105,
      108,
      100,
      34,
      19,
      10,
      5,
      67,
      104,
      105,
      108,
      100,
      18,
      10,
      10,
      2,
      111,
      107,
      24,
      1,
      32,
      1,
      40,
      8,
      98,
      6,
      112,
      114,
      111,
      116,
      111,
      51,
    ],
  )?
}

pure proto2_golden_bytes() -> Bytes {
  bytes.from_ints(
    [
      10,
      12,
      108,
      101,
      103,
      97,
      99,
      121,
      46,
      112,
      114,
      111,
      116,
      111,
      34,
      23,
      10,
      6,
      76,
      101,
      103,
      97,
      99,
      121,
      18,
      13,
      10,
      5,
      118,
      97,
      108,
      117,
      101,
      24,
      7,
      32,
      2,
      40,
      18,
      98,
      6,
      112,
      114,
      111,
      116,
      111,
      50,
    ],
  )?
}

pure default_golden_bytes() -> Bytes {
  bytes.from_ints([10, 13, 100, 101, 102, 97, 117, 108, 116, 46, 112, 114, 111, 116, 111])?
}

pure field_wire_opt(
  name: Str?,
  number: Int?,
  label: Int?,
  kind: Int?,
  type_name: Str,
) -> Result[Bytes, wire.WireError] {
  let parts: List[Bytes] = collect {
    if let n = name {
      let encoded = wire.encode_length_delimited(1, bytes.from_text(n))?
      yield encoded
    }

    if let v = number {
      let encoded = wire.encode_int32_field(3, v)?
      yield encoded
    }

    if let l = label {
      let encoded = wire.encode_enum_field(4, l)?
      yield encoded
    }

    if let t = kind {
      let encoded = wire.encode_enum_field(5, t)?
      yield encoded
    }

    if type_name != "" {
      let encoded = wire.encode_length_delimited(6, bytes.from_text(type_name))?
      yield encoded
    }
  }

  Ok(bytes.concat(parts))
}

pure field_wire(name: Str, number: Int, label: Int, kind: Int, type_name: Str) -> Result[Bytes, wire.WireError] {
  field_wire_opt(name, number, label, kind, type_name)
}

pure message_wire(name: Str, fields: List[Bytes]) -> Result[Bytes, wire.WireError] {
  var parts: List[Bytes] = [wire.encode_length_delimited(1, bytes.from_text(name))?]
  for field in fields {
    parts += [wire.encode_length_delimited(2, field)?]
  }

  Ok(bytes.concat(parts))
}

pure file_wire(name: Str, package: Str, syntax: Str, messages: List[Bytes]) -> Result[Bytes, wire.WireError] {
  var parts: List[Bytes] = [wire.encode_length_delimited(1, bytes.from_text(name))?]
  if package != "" {
    parts += [wire.encode_length_delimited(2, bytes.from_text(package))?]
  }

  if syntax != "" {
    parts += [wire.encode_length_delimited(12, bytes.from_text(syntax))?]
  }

  for message in messages {
    parts += [wire.encode_length_delimited(4, message)?]
  }

  Ok(bytes.concat(parts))
}

pure file_with_field(field: Bytes) -> Result[Bytes, wire.WireError] {
  let message = message_wire("M", [field])?
  file_wire("x.proto", "test", "proto3", [message])
}

test file_descriptor_golden_matches_go_descriptorpb {
  let file = descriptor.decode_file(golden_bytes())?
  assert file.name == "descriptor_golden.proto"
  assert file.package == "oracle.golden"
  assert file.syntax == descriptor.Proto3
  assert file.messages.len() == 2
  assert file.messages[0].name == "Outer"
  assert file.messages[0].fields.len() == 3
  assert file.messages[0].fields[0] == descriptor.FieldDescriptor(
    name: "id",
    number: 1,
    label: .Optional,
    type: .Int32,
    type_name: null,
  )
  assert file.messages[0].fields[1] == descriptor.FieldDescriptor(
    name: "tags",
    number: 2,
    label: .Repeated,
    type: .StringType,
    type_name: null,
  )
  assert file.messages[0].fields[2] == descriptor.FieldDescriptor(
    name: "child",
    number: 3,
    label: .Optional,
    type: .MessageType,
    type_name: ".oracle.golden.Child",
  )
  assert file.messages[1].name == "Child"
  assert file.messages[1].fields == [
    descriptor.FieldDescriptor(
      name: "ok",
      number: 1,
      label: .Optional,
      type: .Boolean,
      type_name: null,
    ),
  ]
}

test proto2_descriptor_golden_matches_go_descriptorpb {
  let file = descriptor.decode_file(proto2_golden_bytes())?
  assert file.name == "legacy.proto"
  assert file.package == null
  assert file.syntax == descriptor.Proto2
  assert file.messages.len() == 1
  assert file.messages[0] == descriptor.MessageDescriptor(
    "Legacy",
    [
      descriptor.FieldDescriptor(
        name: "value",
        number: 7,
        label: .Required,
        type: .Sint64,
        type_name: null,
      ),
    ],
  )
}

test minimal_descriptor_golden_preserves_missing_fields {
  let file = descriptor.decode_file(default_golden_bytes())?
  assert file == descriptor.FileDescriptor(
    name: "default.proto",
    package: null,
    syntax: null,
    messages: [],
  )
}

test explicit_empty_descriptor_fields_preserve_presence {
  let raw = bytes.concat([default_golden_bytes(), b"\x12\0b\0"])
  let file = descriptor.decode_file(raw)?
  assert file.package == ""
  assert file.syntax == descriptor.Empty
  let field = bytes.concat([field_wire("id", 1, 1, 5, "")?, b"2\0"])
  let explicit = descriptor.decode_file(file_with_field(field)?)?
  assert explicit.messages[0].fields[0].type_name == ""
}

test rejects_malformed_wire_fields {
  assert descriptor.decode_file(bytes.from_ints([10])?) is Err(_)
  assert descriptor.decode_file(bytes.from_ints([8, 1])?) is Err(_)
  assert descriptor.decode_file(bytes.from_ints([10, 2, 255, 254])?) is Err(_)
  let truncated_nested = wire.encode_length_delimited(4, bytes.from_ints([10, 5, 97])?)?
  assert descriptor.decode_file(truncated_nested) is Err(_)
  let bad_nested_type = bytes.concat(
    [
      wire.encode_length_delimited(1, bytes.from_text("x.proto"))?,
      wire.encode_length_delimited(4, bytes.from_ints([24, 1])?)?,
    ],
  )?
  assert descriptor.decode_file(bad_nested_type) is Err(_)
}

test rejects_invalid_field_definitions {
  let valid = field_wire("id", 1, 1, 5, "")?
  let valid_file = file_with_field(valid)?
  assert descriptor.decode_file(valid_file)?.messages[0].fields[0].name == "id"
  assert descriptor.decode_file(file_with_field(field_wire_opt(null, 1, 1, 5, "")?)?) is Err(_)
  assert descriptor.decode_file(file_with_field(field_wire_opt("", 1, 1, 5, "")?)?) is Err(_)
  assert descriptor.decode_file(file_with_field(field_wire_opt("id", null, 1, 5, "")?)?) is Err(_)
  assert descriptor.decode_file(file_with_field(field_wire_opt("id", 1, null, 5, "")?)?) is Err(_)
  assert descriptor.decode_file(file_with_field(field_wire_opt("id", 1, 1, null, "")?)?) is Err(_)
  for bad_number in [-1, 0, 19000, 19999, 536870912] {
    assert descriptor.decode_file(file_with_field(field_wire("id", bad_number, 1, 5, "")?)?) is Err(_)
  }

  for bad_label in [0, 4] {
    assert descriptor.decode_file(file_with_field(field_wire("id", 1, bad_label, 5, "")?)?) is Err(_)
  }

  for bad_type in [0, 19] {
    assert descriptor.decode_file(file_with_field(field_wire("id", 1, 1, bad_type, "")?)?) is Err(_)
  }

  let empty_message_name = file_wire("x.proto", "", "proto3", [message_wire("", [valid])?])?
  assert descriptor.decode_file(empty_message_name) is Err(_)
  let unnamed_message = wire.encode_length_delimited(4, wire.encode_length_delimited(2, valid)?)?
  let unnamed_file = bytes.concat([wire.encode_length_delimited(1, bytes.from_text("x.proto"))?, unnamed_message])?
  assert descriptor.decode_file(unnamed_file) is Err(_)
  let missing_file_name = wire.encode_length_delimited(2, bytes.from_text("test"))?
  assert descriptor.decode_file(missing_file_name) is Err(_)
  assert descriptor.decode_file(file_wire("", "", "proto3", [])?) is Err(_)
}

test descriptor_file_size_limit {
  assert descriptor.decode_file(bytes.zero(65537)?) is Err(.FileTooLarge)
}

test rejects_unsupported_descriptor_scope {
  let dependency = wire.encode_length_delimited(3, bytes.from_text("dep.proto"))?
  assert descriptor.decode_file(dependency) is Err(_)
  let named = wire.encode_length_delimited(1, bytes.from_text("x.proto"))?
  let with_dependency = bytes.concat([named, dependency])?
  assert descriptor.decode_file(with_dependency) is Err(_)
  let with_edition_syntax = file_wire("x.proto", "", "editions", [])?
  assert descriptor.decode_file(with_edition_syntax) is Err(_)
  let valid_field = field_wire("id", 1, 1, 5, "")?
  let with_json_name = bytes.concat(
    [valid_field, wire.encode_length_delimited(10, bytes.from_text("id"))?],
  )?
  assert descriptor.decode_file(file_with_field(with_json_name)?) is Err(_)
  for extra in [b"H\0", b"\x88\x01\x01"] {
    let extended = bytes.concat([valid_field, extra])
    assert descriptor.decode_file(file_with_field(extended)?) is Err(_)
  }

  let valid_message = message_wire("M", [valid_field])?
  let with_nested = bytes.concat(
    [valid_message, wire.encode_length_delimited(3, wire.encode_length_delimited(1, bytes.from_text("N"))?)?],
  )?
  let nested_file = file_wire("x.proto", "", "proto3", [with_nested])?
  assert descriptor.decode_file(nested_file) is Err(_)
}
