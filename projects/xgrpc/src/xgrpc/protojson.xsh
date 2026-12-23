##! The JSON form of typed messages, by the ProtoJSON mapping.
##! `encode` writes fields by ascending number under their JSON names, enums
##! by name, 64-bit integers as strings and bytes as base64. The well-known
##! types have their own forms. Unknown fields have no name and are left out,
##! and so are fields that are absent.

use bytes
use json
use xgrpc.message
use xgrpc.schema
use xgrpc.typed

## Why a message has no JSON form.
export error JsonError =
  Typed(error: typed.TypedError) |
  TooLarge(limit: Int) |
  TooDeep(limit: Int) |
  BadValue(type_name: Str, detail: Str)

# How the JSON of a message type is made. All but Plain stand under "value"
# inside an Any.
enum Form {
    Plain,
    Packed,
    Span,
    FieldMask,
    ListValue,
    Struct,
    Timestamp,
    Value,
    Wrapper,
}

const PACKAGE = "google.protobuf."
const NULL_VALUE = "google.protobuf.NullValue"

# Seconds from the start of year 1 to 1970, and to the end of year 9999.
const EPOCH = 62135596800
const LAST_SECOND = 253402300799
const MAX_DURATION = 315576000000
const DAY = 86400

# Names with dots between them, in the form that a field mask can hold.
const MASK_PATH = rx"\A[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*\z"

pure lift(result) {
  match result {
    Ok(v) => v
    Err(e) => return Err(JsonError.Typed(error: e))
  }
}

pure quoted(text: Str) -> Str {
  json.encode(text)?
}

pure form_of(name: Str) -> Form {
  return Plain unless name.starts_with(PACKAGE)

  match name.byte_slice(PACKAGE.byte_len()) {
    "Any" => Packed
    "Duration" => Span
    "FieldMask" => FieldMask
    "ListValue" => ListValue
    "Struct" => Struct
    "Timestamp" => Timestamp
    "Value" => Value
    "BoolValue" | "BytesValue" | "StringValue" | "DoubleValue" | "FloatValue" => Wrapper
    "Int32Value" | "Int64Value" | "UInt32Value" | "UInt64Value" => Wrapper
    else => Plain
  }
}

# 64 unsigned bits in decimal. The last digit goes first, because the number
# may not fit in an Int.
pure unsigned_text(hi: Int, lo: Int) -> Str {
  let low = hi % 10 * 4294967296 + lo
  let rest = hi / 10 * 4294967296 + low / 10
  if rest == 0 { f"{low}" } else { f"{rest}{low % 10}" }
}

pure real_text(value: Float) -> Str {
  return "\"NaN\"" when value != value
  return if value > 0.0 { "\"Infinity\"" } else { "\"-Infinity\"" } when value.abs() == 1.0 / 0.0

  let shown = json.encode(value)?
  if shown.ends_with(".0") { shown.byte_slice(0, shown.byte_len() - 2) } else { shown }
}

pure is_same_binary32(shown: Str, raw: Bytes) -> Bool {
  if let Ok(value) = shown.parse_float() {
    return bytes.pack_float(value, "binary32", "little")? == raw
  }

  false
}

# The shortest digits that give the same binary32. Nine are always enough.
pure real32_text(value: Float) -> Str {
  let plain = real_text(value)
  return plain when plain.starts_with("\"") or plain.byte_len() < 8

  let raw = bytes.pack_float(value, "binary32", "little")?
  for precision in range(9) {
    let shown = value.format_number("e", precision:)?
    return real_text(shown as Float) when is_same_binary32(shown, raw)
  }

  plain
}

pure scalar_text(pool: schema.Pool, field: schema.Field, value: message.Value) -> Result[Str, JsonError] {
  let kind = field.desc.kind
  let shown = match value {
    message.Number(n) => if kind is (.Int64 | .Sint64 | .Sfixed64) { f"\"{n}\"" } else { f"{n}" },
    message.Unsigned(hi, lo) => {
      let digits = unsigned_text(hi, lo)
      if kind is (.UInt64 | .Fixed64) { f"\"{digits}\"" } else { digits }
    },
    message.Real(f) => if kind == .F32 { real32_text(f) } else { real_text(f) },
    message.Flag(b) => if b { "true" } else { "false" },
    message.Text(s) => quoted(s),
    message.Blob(b) => f"\"{b.base64()}\"",
    message.EnumValue(n) => enum_text(pool, field.desc.type_name, n),
    else => { fail .Typed(error: .TypeMismatch(field: field.desc.name)) },
  }
  Ok(shown)
}

pure enum_text(pool: schema.Pool, name: Str, number: Int) -> Str {
  return "null" when name == NULL_VALUE

  if let Ok(found) = pool.enums.get(name) {
    if let Ok(label) = found.names.get(number) { return f"\"{label}\"" }
  }

  f"{number}"
}

# A map key without the quotes that an object member has.
pure key_text(key: message.Value) -> Str {
  match key {
    message.Number(n) => f"\"{n}\""
    message.Unsigned(hi, lo) => f"\"{unsigned_text(hi, lo)}\""
    message.Flag(b) => if b { "\"true\"" } else { "\"false\"" }
    message.Text(s) => quoted(s)
    else => "\"\""
  }
}

# Three digits at a time, as many as the nanoseconds need.
pure fraction(nanos: Int) -> Str {
  return "" when nanos == 0

  var digits = f"{1000000000 + nanos}".byte_slice(1)
  while digits.ends_with("000") { digits = digits.byte_slice(0, digits.byte_len() - 3) }
  f".{digits}"
}

pure two(n: Int) -> Str {
  if n < 10 { f"0{n}" } else { f"{n}" }
}

# RFC 3339 in UTC. The date follows Howard Hinnant's civil_from_days, with
# years that start in March of year 0.
pure timestamp_text(seconds: Int, nanos: Int) -> Result[Str, JsonError] {
  let is_known = seconds >= -EPOCH and seconds <= LAST_SECOND and nanos >= 0 and nanos < 1000000000
  fail .BadValue(type_name: "google.protobuf.Timestamp", detail: f"{seconds} s and {nanos} ns") unless is_known
  let past = seconds + EPOCH
  let days = past / DAY + 306
  let era_day = days % 146097
  let era_year = (era_day - era_day / 1460 + era_day / 36524 - era_day / 146096) / 365
  let year_day = era_day - (365 * era_year + era_year / 4 - era_year / 100)
  let shifted = (5 * year_day + 2) / 153
  let month = if shifted < 10 { shifted + 3 } else { shifted - 9 }
  let year = days / 146097 * 400 + era_year + (if month < 3 { 1 } else { 0 })
  let day = year_day - (153 * shifted + 2) / 5 + 1
  let date = f"{f"{10000 + year}".byte_slice(1)}-{two(month)}-{two(day)}"
  let clock = past % DAY
  let time = f"{two(clock / 3600)}:{two(clock / 60 % 60)}:{two(clock % 60)}"
  Ok(f"\"{date}T{time}{fraction(nanos)}Z\"")
}

pure duration_text(seconds: Int, nanos: Int) -> Result[Str, JsonError] {
  let is_small = seconds >= -MAX_DURATION and seconds <= MAX_DURATION and nanos > -1000000000 and nanos < 1000000000
  let is_mixed = (seconds > 0 and nanos < 0) or (seconds < 0 and nanos > 0)
  fail .BadValue(type_name: "google.protobuf.Duration", detail: f"{seconds} s and {nanos} ns") when is_mixed or ! is_small
  let sign = if seconds < 0 or nanos < 0 { "-" } else { "" }
  let whole = if seconds < 0 { -seconds } else { seconds }
  Ok(f"\"{sign}{whole}{fraction(if nanos < 0 { -nanos } else { nanos })}s\"")
}

# A path in snake case, unless its JSON form would read back as another one.
pure mask_path(path: Str) -> Result[Str, JsonError] {
  let camel = schema.lower_camel(path)
  let is_kept = MASK_PATH.matches(path) and snake_case(camel) == path
  fail .BadValue(type_name: "google.protobuf.FieldMask", detail: f"path '{path}'") unless is_kept
  Ok(camel)
}

pure snake_case(name: Str) -> Str {
  rx"[A-Z]".replace(name, with: "_$0").lower()
}

pure number_at(item: typed.Message, number: Int) -> Int {
  if let Ok(value) = item.fields.get(number) {
    if let .Scalar(scalar) = value { return message.int_of(scalar) ?? 0 }
  }

  0
}

pure items_at(item: typed.Message, number: Int) -> List[typed.Value] {
  if let Ok(value) = item.fields.get(number) {
    if let .Items(items) = value { return items }
  }

  []
}

pure mask_text(item: typed.Message) -> Result[Str, JsonError] {
  let paths: List[Str] = collect {
    for value in items_at(item, 1) {
      if let .Scalar(scalar) = value { yield mask_path(message.text_of(scalar) ?? "")? }
    }
  }

  Ok(quoted(paths.join(",")))
}

# The bare value of a wrapper, which is zero when absent.
pure wrapper_text(pool: schema.Pool, item: typed.Message) -> Result[Str, JsonError] {
  let field = lift(typed.type_of(pool, item.type_name))?.fields[1]
  let value = item.fields.get(1) ?? .Scalar(typed.zero_of(field.desc.kind))
  if let .Scalar(scalar) = value { scalar_text(pool, field, scalar) } else { mismatch(field) }
}

pure mismatch(field: schema.Field) -> Result[Str, JsonError] {
  Err(.Typed(error: .TypeMismatch(field: field.desc.name)))
}

# A google.protobuf.Value is its only member. JSON numbers are finite.
pure value_text(pool: schema.Pool, item: typed.Message, depth: Int, limits: typed.Limits) -> Result[Str, JsonError] {
  let own = lift(typed.type_of(pool, item.type_name))?
  for {key, value} in item.fields {
    guard let field = own.fields.get(key) else { continue }
    let shown = field_text(pool, field, value, depth, limits)?
    if let .Scalar(.Real(_)) = value {
      fail .BadValue(type_name: "google.protobuf.Value", detail: "number is not finite") when shown.starts_with("\"")
    }

    return Ok(shown)
  }

  Err(.BadValue(type_name: "google.protobuf.Value", detail: "no kind is set"))
}

## The message type that a type URL names after its last slash.
export pure type_in_url(url: Str) -> Result[Str, JsonError] {
  let parts = url.split("/")
  fail .BadValue(type_name: "google.protobuf.Any", detail: f"type URL '{url}'") when parts.len() < 2 or parts[-1] == ""
  Ok(parts[-1])
}

# The packed message with its type URL as the member "@type".
pure any_text(pool: schema.Pool, item: typed.Message, depth: Int, limits: typed.Limits) -> Result[Str, JsonError] {
  var url = ""
  var body = b""
  for value in item.fields.values() {
    match value {
      typed.Scalar(.Text(found)) => url = found
      typed.Scalar(.Blob(found)) => body = found
      else => ()
    }
  }

  return Ok("{}") when url == "" and body.is_empty()
  let name = type_in_url(url)?
  let inner_limits = {...limits, max_depth: limits.max_depth - depth - 1}
  let inner = lift(typed.decode(pool, name, body, limits: inner_limits))?
  let head = f"\"@type\":{quoted(url)}"
  if form_of(name) != Plain { return Ok(f"{{{head},\"value\":{message_text(pool, inner, depth + 1, limits)?}}}") }

  Ok(f"{{{[head, @members(pool, inner, depth + 1, limits)?].join(",")}}}")
}

pure single_text(
  pool: schema.Pool,
  field: schema.Field,
  value: typed.Value,
  depth: Int,
  limits: typed.Limits,
) -> Result[Str, JsonError] {
  match value {
    typed.Scalar(scalar) => scalar_text(pool, field, scalar)
    typed.Node(inner) => {
      return mismatch(field) when inner.type_name != field.desc.type_name
      message_text(pool, inner, depth + 1, limits)
    }
    else => mismatch(field)
  }
}

pure field_text(
  pool: schema.Pool,
  field: schema.Field,
  value: typed.Value,
  depth: Int,
  limits: typed.Limits,
) -> Result[Str, JsonError] {
  match value {
    typed.Items(items) => {
      let shown = [single_text(pool, field, item, depth, limits)? for item in items]
      Ok(f"[{shown.join(",")}]")
    }
    typed.Dict(entries) => {
      let target = lift(typed.type_of(pool, field.desc.type_name))?.fields[2]
      let shown = [
        f"{key_text(pair.key)}:{single_text(pool, target, pair.value, depth + 1, limits)?}"
        for pair in entries.values()
      ]
      Ok(f"{{{shown.join(",")}}}")
    }
    else => single_text(pool, field, value, depth, limits)
  }
}

# The fields of a message as members of an object.
pure members(pool: schema.Pool, item: typed.Message, depth: Int, limits: typed.Limits) -> Result[List[Str], JsonError] {
  let own = lift(typed.type_of(pool, item.type_name))?
  let out: List[Str] = collect {
    for {key, value} in item.fields {
      guard let field = own.fields.get(key) else { fail .Typed(error: .UnknownField(name: f"{own.name}.{key}")) }
      if let .Scalar(scalar) = value {
        continue when ! field.presence and typed.is_zero(scalar)
      }

      yield f"{quoted(field.json_name)}:{field_text(pool, field, value, depth, limits)?}"
    }
  }

  Ok(out)
}

pure message_text(pool: schema.Pool, item: typed.Message, depth: Int, limits: typed.Limits) -> Result[Str, JsonError] {
  fail .TooDeep(limit: limits.max_depth) when depth > limits.max_depth
  let shown = match form_of(item.type_name) {
    Plain => f"{{{members(pool, item, depth, limits)?.join(",")}}}",
    Packed => any_text(pool, item, depth, limits)?,
    Span => duration_text(number_at(item, 1), number_at(item, 2))?,
    FieldMask => mask_text(item)?,
    ListValue => only_text(pool, item, "[]", depth, limits)?,
    Struct => only_text(pool, item, "{}", depth, limits)?,
    Timestamp => timestamp_text(number_at(item, 1), number_at(item, 2))?,
    Value => value_text(pool, item, depth, limits)?,
    Wrapper => wrapper_text(pool, item)?,
  }
  fail .TooLarge(limit: limits.max_bytes) when shown.byte_len() > limits.max_bytes
  Ok(shown)
}

# The list or map in field 1 in place of its message.
pure only_text(
  pool: schema.Pool,
  item: typed.Message,
  empty: Str,
  depth: Int,
  limits: typed.Limits,
) -> Result[Str, JsonError] {
  guard let value = item.fields.get(1) else { return Ok(empty) }
  field_text(pool, lift(typed.type_of(pool, item.type_name))?.fields[1], value, depth, limits)
}

## Write a message as JSON on one line. A message packed in an Any must have
## its type in the pool.
export pure encode(
  pool: schema.Pool,
  item: typed.Message,
  limits: typed.Limits = typed.DEFAULT_LIMITS,
) -> Result[Str, JsonError] {
  lift(typed.check_required(pool, item))
  message_text(pool, item, 0, limits)
}
