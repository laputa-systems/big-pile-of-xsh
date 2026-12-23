##! Drives xgrpc.typed for the comparison in dev/oracle/typed_test.go.

use bytes
use xgrpc.message
use xgrpc.protojson
use xgrpc.schema
use xgrpc.show
use xgrpc.typed

const TEXTS = ["", "a", "naïve", "\0\u{7f}", "日本語 text", "😀"]
const REALS = [0.0, -0.0, 1.5, -2.25, 3.4028234663852886e38, 5e-324, 1e300, 0.1]
const EDGES = [0, 1, -1, 127, 128, 2147483647, -2147483648, 300]

pure mix(seed: Int, salt: Int) -> Int {
  var x = seed.word_xor(salt * 2654435761 + 88172645463325252)
  for _ in range(3) {
    x = x.word_xor(x.word_shl(13))
    x = x.word_xor(x.word_shr(7))
    x = x.word_xor(x.word_shl(17))
  }

  x
}

# A number from 0 below `bound`.
pure below(seed: Int, salt: Int, bound: Int) -> Int {
  mix(seed, salt).word_shr(1) % bound
}

# A value of every kind, half of the time from the edges of its range.
pure some_scalar(pool: schema.Pool, field: schema.Field, seed: Int) -> message.Value {
  let bits = mix(seed, 1)
  let is_edge = below(seed, 2, 2) == 0
  let edge = EDGES[below(seed, 3, EDGES.len())]
  let low = bits.word_and(4294967295)
  let high = bits.word_shr(32)
  match field.desc.kind {
    message.Int32 | .Sint32 | .Sfixed32 => .Number(if is_edge { edge } else { bits.word_sar(32) })
    message.Int64 | .Sint64 | .Sfixed64 => .Number(if is_edge { edge } else { bits })
    message.UInt32 | .Fixed32 => .Unsigned(0, if is_edge { edge.word_and(4294967295) } else { low })
    message.UInt64 | .Fixed64 => {
      if is_edge { .Unsigned(edge.word_shr(32), edge.word_and(4294967295)) } else { .Unsigned(high, low) }
    }
    message.F32 => {
      let real = REALS[below(seed, 4, REALS.len())]
      (.Real)(if is_edge and real.abs() < 1e40 and real != 0.1 { real } else { low.float() / 16777216.0 - 128.0 })
    }
    message.F64 => .Real(if is_edge { REALS[below(seed, 4, REALS.len())] } else { bits.float() / 3.0 })
    message.Boolean => .Flag(low % 2 == 1)
    message.StrKind => .Text(TEXTS[below(seed, 5, TEXTS.len())].repeat(1 + below(seed, 6, 3))?)
    message.BytesKind => .Blob(bytes.pack_be(low, 4)?.slice(0, below(seed, 7, 5)))
    else => {
      let numbers = pool.enums[field.desc.type_name].names.keys()
      (.EnumValue)(numbers[below(seed, 8, numbers.len())])
    }
  }
}

pure some_single(pool: schema.Pool, field: schema.Field, seed: Int, depth: Int) -> Result[typed.Value] {
  if field.desc.kind == .Nested {
    return Ok(.Node(some_message(pool, field.desc.type_name, seed, depth + 1)?))
  }

  Ok(.Scalar(some_scalar(pool, field, seed)))
}

pure some_value(pool: schema.Pool, field: schema.Field, seed: Int, depth: Int) -> Result[typed.Value] {
  return some_single(pool, field, seed, depth) when ! field.desc.repeated

  let count = below(seed, 11, 4)
  if field.map {
    let entry = typed.type_of(pool, field.desc.type_name)?
    let pairs: List[typed.Pair] = [
      typed.Pair(
        some_scalar(pool, entry.fields[1], mix(seed, 20 + i)),
        some_single(pool, entry.fields[2], mix(seed, 40 + i), depth)?,
      )
      for i in range(count)
    ]
    return Ok(typed.dict(pairs))
  }

  Ok(.Items([some_single(pool, field, mix(seed, 60 + i), depth)? for i in range(count)]))
}

# A message built through the public setter, with required fields present.
pure some_message(pool: schema.Pool, name: Str, seed: Int, depth: Int) -> Result[typed.Message] {
  let own = typed.type_of(pool, name)?
  var out = typed.empty(pool, name)?
  let numbers = own.fields.keys()
  return Ok(out) when numbers.is_empty()

  let count = if depth > 3 { 0 } else { 1 + below(seed, 12, 14 / depth) }
  let chosen = [numbers[below(seed, 100 + i, numbers.len())] for i in range(count)]
  for {key, value: field} in own.fields {
    continue when ! field.required and key not in chosen
    # This type uses the message_set wire format.
    continue when field.desc.type_name.ends_with(".MessageSetCorrect")

    out = typed.with_field(pool, out, field.desc.name, some_value(pool, field, mix(seed, 1000 + key), depth)?)?
  }

  Ok(out)
}

pure kind_name(kind: message.Kind) -> Str {
  match kind {
    message.Int32 => "int32"
    message.Int64 => "int64"
    message.UInt32 => "uint32"
    message.UInt64 => "uint64"
    message.Sint32 => "sint32"
    message.Sint64 => "sint64"
    message.Fixed32 => "fixed32"
    message.Fixed64 => "fixed64"
    message.Sfixed32 => "sfixed32"
    message.Sfixed64 => "sfixed64"
    message.F32 => "float"
    message.F64 => "double"
    message.Boolean => "bool"
    message.StrKind => "string"
    message.BytesKind => "bytes"
    message.EnumKind => "enum"
    message.Nested => "message"
  }
}

pure flags(field: schema.Field) -> Str {
  let names = [
    if field.desc.repeated { "repeated" } else { "" },
    if field.desc.packed { "packed" } else { "" },
    if field.required { "required" } else { "" },
    if field.presence { "presence" } else { "" },
    if field.group { "group" } else { "" },
    if field.map { "map" } else { "" },
  ]
  [name for name in names if name != ""].join(",")
}

proc describe(pool: schema.Pool) [io] {
  for {key, value} in pool.messages {
    print f"message {key} set={value.message_set}"
    for {key: number, value: field} in value.fields {
      let oneof = if let index = field.oneof { value.oneofs[index].name } else { "" }
      print f"field {number} {field.desc.name} {kind_name(field.desc.kind)} {field.desc.type_name} [{flags(field)}] {oneof}"
    }
  }

  for {key, value} in pool.enums {
    print f"enum {key} closed={value.closed}"
    for {key: number, value: name} in value.names { print f"value {number} {name}" }
  }

  for {key, value} in pool.services {
    print f"service {key}"
    for method in value.methods {
      print f"method {method.name} {method.input} {method.output} {method.client_streaming} {method.server_streaming}"
    }
  }
}

pure error_name(error: typed.TypedError) -> Str {
  if let typed.TypedError.Wire {error: inner, ..} = error { f"Wire.{inner.message}" } else { error.message }
}

proc decode_rows(pool: schema.Pool, rows: Path) [fs, error, io] {
  for line in rows.lines()? {
    let row = line.split(" ")
    match typed.decode(pool, row[0], row[1].base64_decode()?) {
      Ok(item) => {
        let raw = typed.encode(pool, item)?
        print f"ok {raw.base64()} {show.text(item)}"
      }
      Err(error) => print f"error {error_name(error)}"
    }
  }
}

# Each row as JSON on one line.
proc write_json(pool: schema.Pool, rows: Path) [fs, error, io] {
  for line in rows.lines()? {
    let row = line.split(" ")
    match protojson.encode(pool, typed.decode(pool, row[0], row[1].base64_decode()?)?) {
      Ok(text) => print f"ok {text}"
      Err(error) => print f"error {error.message}"
    }
  }
}

# Each row holds JSON and gives a message, in the form of decode_rows.
proc read_json(pool: schema.Pool, rows: Path) [fs, error, io] {
  for line in rows.lines()? {
    let row = line.split(" ")
    match protojson.decode(pool, row[0], row[1].base64_decode()?.utf8()?) {
      Ok(item) => print f"ok {typed.encode(pool, item)?.base64()} {show.text(item)}"
      Err(error) => print f"error {error.message}"
    }
  }
}

## Modes: `load SET...`, `schema SET`, `decode SET ROWS`, `write SET ROWS`,
## `read SET ROWS`,
## `generate SET TYPE SEED COUNT`.
proc main(mode: Str, set: Path, ...rest: List[Str]) [fs, error, io] {
  if mode == "load" {
    for path in [set, @[fp"{item}" for item in rest]] {
      match schema.load(path.read_bytes()?) {
        Ok(_) => print "ok"
        Err(error) => print f"error {error.message}"
      }
    }

    return
  }

  let pool = schema.load(set.read_bytes()?)?
  match mode {
    "schema" => describe(pool)
    "decode" => decode_rows(pool, fp"{rest[0]}")?
    "write" => write_json(pool, fp"{rest[0]}")?
    "read" => read_json(pool, fp"{rest[0]}")?
    "generate" => {
      let seed = rest[1] as Int
      for index in range(rest[2] as Int) {
        let item = some_message(pool, rest[0], mix(seed, index), 1)?
        let raw = typed.encode(pool, item)?
        print f"ok {raw.base64()} {show.text(item)}"
      }
    }
    else => fail f"unknown mode {mode}"
  }
}
