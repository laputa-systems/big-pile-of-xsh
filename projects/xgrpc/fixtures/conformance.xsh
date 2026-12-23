##! A conformance testee for Protobuf and JSON payloads, in and out. It speaks
##! the pipe protocol
##! of upstream's conformance_test_runner: four bytes of little-endian
##! length and a ConformanceRequest on stdin, the same for a
##! ConformanceResponse on stdout, until stdin ends.
##!
##! The argument is a descriptor set with conformance.proto and the test
##! messages. Requests that xgrpc does not support are answered `skipped`.

use bytes
use io
use xgrpc.message
use xgrpc.protojson
use xgrpc.schema
use xgrpc.typed

const REQUEST = "conformance.ConformanceRequest"
const RESPONSE = "conformance.ConformanceResponse"
const PROTOBUF = 1
const JSON = 2
const JSON_IGNORE_UNKNOWN_PARSING_TEST = 3

# A request holds a payload of at most 4 MiB and three short fields.
const MAX_REQUEST = 4198400
const LIMITS: typed.Limits = typed.Limits(max_bytes: 4198400, max_depth: 100)

# Read `count` bytes, or fewer when stdin ends.
proc read_up_to(count: Int) -> Result[Bytes] {
  var missing = count
  let parts: List[Bytes] = collect {
    while missing > 0 {
      let part = io.stdin_read(missing)?
      break when part.is_empty()
      yield part
      missing -= part.len()
    }
  }

  Ok(bytes.concat(parts))
}

pure answer(field: Str, value: message.Value) -> Map[message.Value] {
  {[field]: value}
}

pure skip(reason: Str) -> Map[message.Value] {
  answer("skipped", .Text(reason))
}

pure number_of(pool: schema.Pool, item: typed.Message, name: Str) -> Result[Int] {
  if let value = typed.get(pool, item, name)? {
    if let .Scalar(scalar) = value { return Ok(message.int_of(scalar) ?? 0) }
  }

  Ok(0)
}

pure scalar_of(pool: schema.Pool, item: typed.Message, name: Str) -> Result[message.Value?] {
  if let value = typed.get(pool, item, name)? {
    if let .Scalar(scalar) = value { return Ok(scalar) }
  }

  Ok(null)
}

pure text_field(pool: schema.Pool, item: typed.Message, name: Str) -> Result[Str?] {
  Ok(if let value = scalar_of(pool, item, name)? { message.text_of(value) } else { null })
}

pure blob_of(value: message.Value?) -> Bytes {
  if let scalar = value {
    if let .Blob(data) = scalar { return data }
  }

  b""
}

pure written(pool: schema.Pool, item: typed.Message, format: Int) -> Map[message.Value] {
  if format == JSON {
    return match protojson.encode(pool, item) {
      Ok(text) => answer("json_payload", .Text(text)),
      Err(error) => answer("serialize_error", .Text(error.message)),
    }
  }

  match typed.encode(pool, item) {
    Ok(data) => answer("protobuf_payload", .Blob(data))
    Err(error) => answer("serialize_error", .Text(error.message))
  }
}

pure respond(pool: schema.Pool, request: typed.Message) -> Result[Map[message.Value]] {
  let format = number_of(pool, request, "requested_output_format")?
  return Ok(skip("output is neither Protobuf nor JSON")) unless format in [PROTOBUF, JSON]

  let kind = text_field(pool, request, "message_type")? ?? ""
  let result = if let input = scalar_of(pool, request, "protobuf_payload")? {
    typed.decode(pool, kind, blob_of(input))
  } else if let text = text_field(pool, request, "json_payload")? {
    let ignore_unknown = number_of(pool, request, "test_category")? == JSON_IGNORE_UNKNOWN_PARSING_TEST
    match protojson.decode(pool, kind, text, ignore_unknown:) {
      Ok(item) => Ok(item)
      Err(protojson.JsonError.Typed {error}) => Err(error)
      Err(error) => return Ok(answer("parse_error", .Text(error.message)))
    }
  } else {
    return Ok(skip("input is neither Protobuf nor JSON"))
  }
  match result {
    Ok(item) => Ok(written(pool, item, format))
    Err(typed.TypedError.UnknownType {name}) => Ok(skip(f"no message type {name}"))
    Err(typed.TypedError.UnsupportedType {name, detail}) => Ok(skip(f"{name} uses {detail}"))
    Err(error) => Ok(answer("parse_error", .Text(error.message)))
  }
}

proc main(set: Path) [fs, error, io] {
  let pool = schema.load(set.read_bytes()?)?
  loop {
    let head = read_up_to(4)?
    return when head.is_empty()

    fail "stdin ended inside a length" when head.len() < 4
    let size = bytes.unpack_le(head, 4)?
    fail f"request of {size} bytes" when size > MAX_REQUEST
    let body = read_up_to(size)?
    fail "stdin ended inside a request" when body.len() < size
    let request = typed.decode(pool, REQUEST, body, limits: LIMITS)?
    var response = typed.empty(pool, RESPONSE)?
    for {key, value} in respond(pool, request)? {
      response = typed.with_field(pool, response, key, .Scalar(value))?
    }

    let raw = typed.encode(pool, response, limits: LIMITS)?
    io.write_stdout_bytes(bytes.concat([bytes.pack_le(raw.len(), 4)?, raw]))
    io.flush_stdout()
  }
}
