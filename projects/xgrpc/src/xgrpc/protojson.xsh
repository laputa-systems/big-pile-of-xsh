##! The JSON form of typed messages, by the ProtoJSON mapping.
##! `encode` writes fields by ascending number under their JSON names, enums
##! by name, 64-bit integers as strings and bytes as base64. The well-known
##! types have their own forms. Unknown fields have no name and are left out,
##! and so are fields that are absent.
##! `decode` also takes the names of the .proto file, numbers in strings and enum
##! numbers. It refuses a field that is given twice.

use bytes
use json
use xgrpc.jsontext
use xgrpc.message
use xgrpc.schema
use xgrpc.typed

## Why a message has no JSON form, or why JSON is not a message.
export error JsonError =
  Typed(error: typed.TypedError) |
  Syntax(error: jsontext.SyntaxError) |
  UnknownName(name: Str) |
  Duplicate(name: Str) |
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

const TIME = rx"\A([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.([0-9]{1,9}))?(?:Z|([+-])([0-9]{2}):([0-9]{2}))\z"
const PLAIN_NUMBER = rx"\A-?(0|[1-9][0-9]*)\z"
const BASE64 = rx"\A([A-Za-z0-9+/]*|[A-Za-z0-9_-]*)={0,2}\z"
const SPAN = rx"\A(-?)(0|[1-9][0-9]{0,11})(?:\.([0-9]{1,9}))?s\z"

# A decimal exponent beyond the digits of any text that is read.
const LARGE = 99999999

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

  Ok(f"{{{[head, @member_texts(pool, inner, depth + 1, limits)?].join(",")}}}")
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
      # An entry is a message of its own on the wire.
      fail .TooDeep(limit: limits.max_depth) when depth >= limits.max_depth
      let shown = [
        f"{key_text(pair.key)}:{single_text(pool, target, pair.value, depth + 1, limits)?}"
        for pair in entries.values()
      ]
      Ok(f"{{{shown.join(",")}}}")
    }
    else => single_text(pool, field, value, depth, limits)
  }
}

# The items of a MessageSet have no names here.
pure plain_type(pool: schema.Pool, name: Str) -> Result[schema.MessageType, JsonError] {
  let own = lift(typed.type_of(pool, name))?
  fail .Typed(error: .UnsupportedType(name:, detail: "MessageSet, which has no JSON form")) when own.message_set
  Ok(own)
}

# The fields of a message as members of an object.
pure member_texts(
  pool: schema.Pool,
  item: typed.Message,
  depth: Int,
  limits: typed.Limits,
) -> Result[List[Str], JsonError] {
  let own = plain_type(pool, item.type_name)?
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
    Plain => f"{{{member_texts(pool, item, depth, limits)?.join(",")}}}",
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

# What decoding needs at every level.
type Reader = {pool: schema.Pool, ignore_unknown: Bool, limits: typed.Limits}

pure bad(type_name: Str, detail: Str) -> Result[typed.Message, JsonError] {
  Err(.BadValue(type_name: f"{PACKAGE}{type_name}", detail:))
}

pure wrong_type(field: schema.Field) -> typed.TypedError {
  typed.TypedError.TypeMismatch(field: field.desc.name)
}

pure out_of_range(field: schema.Field) -> typed.TypedError {
  typed.TypedError.OutOfRange(field: field.desc.name)
}

# The number as a sign and digits without leading zeros, or null when it is
# not whole. More than 20 digits give a number that no integer field holds.
pure whole_digits(text: Str) -> Str? {
  let is_negative = text.starts_with("-")
  let parts = (if is_negative { text.byte_slice(1) } else { text }).lower().split("e")
  let point = parts[0].split(".")
  let decimals = if point.len() > 1 { point[1] } else { "" }
  let digits = rx"\A0+".replace(point[0] + decimals, with: "")
  return "0" when digits == ""

  let kept = rx"0+\z".replace(digits, with: "")
  let zeros = digits.byte_len() - kept.byte_len()
  let exponent = if parts.len() > 1 { parts[1] } else { "0" }
  # An exponent beyond Int is too large, or leaves a fraction.
  let given = if let Ok(n) = exponent.parse_int() { n } else if exponent.starts_with("-") { -LARGE } else { LARGE }
  let shift = if given > LARGE { LARGE } else if given < -LARGE { -LARGE } else { given }
  let scale = shift - decimals.byte_len() + zeros
  return null when scale < 0

  let size = kept.byte_len() + scale
  let shown = if size > 20 { "9".repeat(21)? } else { kept + "0".repeat(scale)? }
  if is_negative { f"-{shown}" } else { shown }
}

# At most 20 digits as two words, or null above 64 bits.
pure unsigned_of(digits: Str) -> message.Value? {
  let size = digits.byte_len()
  return null when size > 20 or digits.starts_with("-")

  if size < 19 {
    let small = digits as Int
    return .Unsigned(small / 4294967296, small % 4294967296)
  }

  let high = digits.byte_slice(0, size - 9) as Int
  let low = high % 4294967296 * 1000000000 + digits.byte_slice(size - 9) as Int
  let top = high / 4294967296 * 1000000000 + low / 4294967296
  if top > 4294967295 { null } else { .Unsigned(top, low % 4294967296) }
}

pure read_integer(field: schema.Field, text: Str) -> Result[message.Value, JsonError] {
  fail .Typed(error: wrong_type(field)) unless jsontext.is_number(text)
  guard let digits = whole_digits(text) else { fail .Typed(error: wrong_type(field)) }
  if field.desc.kind is (.UInt32 | .UInt64 | .Fixed32 | .Fixed64) {
    guard let words = unsigned_of(digits) else { fail .Typed(error: out_of_range(field)) }
    if let .Unsigned(hi, _) = words {
      fail .Typed(error: out_of_range(field)) when hi > 0 and field.desc.kind is (.UInt32 | .Fixed32)
    }

    return Ok(words)
  }

  let number = if let Ok(n) = digits.parse_int() { n } else { fail .Typed(error: out_of_range(field)) }
  if ! (field.desc.kind is (.Int64 | .Sint64 | .Sfixed64)) {
    fail .Typed(error: out_of_range(field)) when number < -2147483648 or number > 2147483647
  }

  Ok(if field.desc.kind == .EnumKind { .EnumValue(number) } else { .Number(number) })
}

# Digits that a pattern has matched.
pure int_of(digits: Str) -> Int {
  digits as Int
}

pure real_of(text: Str) -> Float {
  text as Float
}

pure rounded32(value: Float) -> Float {
  bytes.unpack_float(bytes.pack_float(value, "binary32", "little")?, 0, "binary32", "little")?
}

pure read_real(field: schema.Field, text: Str) -> Result[message.Value, JsonError] {
  fail .Typed(error: wrong_type(field)) unless jsontext.is_number(text)
  let kept = if field.desc.kind == .F32 { real_of(text) |> rounded32(_) } else { real_of(text) }
  fail .Typed(error: out_of_range(field)) when kept.abs() == 1.0 / 0.0
  Ok(.Real(kept))
}

# Base64 of either alphabet, with or without padding. Spare bits in the last
# character are dropped, which base64_decode would refuse.
pure read_bytes(text: Str) -> Bytes? {
  return null unless BASE64.matches(text)
  return null when text.ends_with("=") and text.byte_len() % 4 != 0

  let plain = text.translate("-_", "+/").delete("=")
  let extra = plain.byte_len() % 4
  return null when extra == 1

  let filled = if extra == 0 { plain } else { plain + "A".repeat(4 - extra)? }
  if let Ok(data) = filled.base64_decode() { data.slice(0, plain.byte_len() * 3 / 4) } else { null }
}

# An enum by name or number. Null means that the name is unknown and ignored.
pure read_enum(reader: Reader, field: schema.Field, node: jsontext.Node) -> Result[message.Value?, JsonError] {
  let name = field.desc.type_name
  let own = reader.pool.enums[name]
  match node {
    jsontext.Nothing => {
      fail .Typed(error: wrong_type(field)) when name != NULL_VALUE
      Ok(.EnumValue(0))
    }
    jsontext.Text(label) => {
      if let Ok(number) = own.numbers.get(label) { return Ok(.EnumValue(number)) }
      fail .UnknownName(name: f"{name}.{label}") unless reader.ignore_unknown
      Ok(null)
    }
    jsontext.Number(text) => {
      let value = read_integer(field, text)?
      if own.closed and own.names.get(message.int_of(value) ?? 0) is Err(_) {
        fail .UnknownName(name: f"{name}.{text}") unless reader.ignore_unknown
        return Ok(null)
      }

      Ok(value)
    }
    else => fail .Typed(error: wrong_type(field))
  }
}

pure read_scalar(reader: Reader, field: schema.Field, node: jsontext.Node) -> Result[message.Value?, JsonError] {
  match field.desc.kind {
    message.EnumKind => read_enum(reader, field, node)
    message.Boolean => if let .Flag(value) = node { Ok(.Flag(value)) } else { Err(.Typed(error: wrong_type(field))) }
    message.StrKind => if let .Text(value) = node { Ok(.Text(value)) } else { Err(.Typed(error: wrong_type(field))) }
    message.BytesKind => {
      if let .Text(value) = node {
        if let data = read_bytes(value) { return Ok(.Blob(data)) }
      }

      Err(.Typed(error: wrong_type(field)))
    }
    message.F32 | .F64 => {
      match node {
        jsontext.Number(text) => Ok(read_real(field, text)?)
        jsontext.Text("NaN") => Ok(.Real(0.0 / 0.0))
        jsontext.Text("Infinity") => Ok(.Real(1.0 / 0.0))
        jsontext.Text("-Infinity") => Ok(.Real(-1.0 / 0.0))
        jsontext.Text(text) => Ok(read_real(field, text)?)
        else => Err(.Typed(error: wrong_type(field)))
      }
    }
    else => {
      match node {
        jsontext.Number(text) => Ok(read_integer(field, text)?)
        jsontext.Text(text) => Ok(read_integer(field, text)?)
        else => Err(.Typed(error: wrong_type(field)))
      }
    }
  }
}

pure read_key(reader: Reader, field: schema.Field, name: Str) -> Result[message.Value, JsonError] {
  if field.desc.kind == .Boolean {
    fail .Typed(error: wrong_type(field)) unless name in ["true", "false"]
    return Ok(.Flag(name == "true"))
  }

  # A key is a plain number, where a value may be "1.0" or "1e2".
  let is_unsigned = field.desc.kind is (.UInt32 | .UInt64 | .Fixed32 | .Fixed64)
  let is_key = field.desc.kind == .StrKind or (PLAIN_NUMBER.matches(name) and ! (is_unsigned and name.starts_with("-")))
  fail .Typed(error: wrong_type(field)) unless is_key
  guard let key = read_scalar(reader, field, .Text(name))? else { fail .Typed(error: wrong_type(field)) }
  Ok(key)
}

# JSON null is a value of these, and elsewhere stands for an absent field.
pure takes_null(field: schema.Field) -> Bool {
  field.desc.type_name in [NULL_VALUE, "google.protobuf.Value"]
}

# One value that is not a list or a map. Null means that it is ignored.
pure read_single(
  reader: Reader,
  field: schema.Field,
  node: jsontext.Node,
  depth: Int,
) -> Result[typed.Value?, JsonError] {
  fail .Typed(error: wrong_type(field)) when node == .Nothing and ! takes_null(field)
  return Ok(.Node(read_message(reader, field.desc.type_name, node, depth + 1)?)) when field.desc.kind == .Nested

  guard let value = read_scalar(reader, field, node)? else { return Ok(null) }
  Ok(.Scalar(value))
}

pure read_list(reader: Reader, field: schema.Field, node: jsontext.Node, depth: Int) -> Result[typed.Value, JsonError] {
  let nodes = if let .Items(found) = node { found } else { fail .Typed(error: wrong_type(field)) }
  let items: List[typed.Value] = collect {
    for item in nodes {
      if let value = read_single(reader, field, item, depth)? { yield value }
    }
  }

  Ok(.Items(items))
}

pure read_map(reader: Reader, field: schema.Field, node: jsontext.Node, depth: Int) -> Result[typed.Value, JsonError] {
  let entries = if let .Object(found) = node { found } else { fail .Typed(error: wrong_type(field)) }
  let own = lift(typed.type_of(reader.pool, field.desc.type_name))?
  fail .TooDeep(limit: reader.limits.max_depth) when depth >= reader.limits.max_depth and ! entries.is_empty()
  var out: Map[typed.Pair] = {}
  for entry in entries {
    let key = read_key(reader, own.fields[1], entry.name)?
    let text = typed.key_text(key)
    # "0" and "-0" are one number.
    fail .Duplicate(name: entry.name) when text in out
    if let value = read_single(reader, own.fields[2], entry.value, depth + 1)? { out[text] = typed.Pair(key, value) }
  }

  Ok(.Dict(out))
}

# The members of an object as the fields of `name`.
pure read_fields(
  reader: Reader,
  name: Str,
  members: List[jsontext.Member],
  depth: Int,
) -> Result[typed.Message, JsonError] {
  let own = plain_type(reader.pool, name)?
  var fields: Map[Int, typed.Value] = {}
  var seen: Set[Int] = set.empty()
  var chosen: Set[Int] = set.empty()
  for member in members {
    let names = if member.name in own.json_numbers { own.json_numbers } else { own.numbers }
    guard let number = names.get(member.name) else {
      fail .UnknownName(name: f"{name}.{member.name}") unless reader.ignore_unknown
      continue
    }

    fail .Duplicate(name: f"{name}.{member.name}") when number in seen
    seen = seen.add(number)
    let field = own.fields[number]
    continue when member.value == .Nothing and (field.desc.repeated or ! takes_null(field))

    if let index = field.oneof {
      fail .Duplicate(name: f"{name}.{own.oneofs[index].name}") when index in chosen
      chosen = chosen.add(index)
    }

    let found = if field.map {
      read_map(reader, field, member.value, depth)?
    } else if field.desc.repeated {
      read_list(reader, field, member.value, depth)?
    } else {
      read_single(reader, field, member.value, depth)?
    }
    guard let value = found else { continue }
    fields[number] = value unless is_absent(field, value)
  }

  Ok(typed.Message(type_name: name, fields:, unknown: []))
}

pure is_absent(field: schema.Field, value: typed.Value) -> Bool {
  match value {
    typed.Scalar(scalar) => ! field.presence and ! field.required and typed.is_zero(scalar)
    typed.Items(items) => items.is_empty()
    typed.Dict(entries) => entries.is_empty()
    typed.Node(_) => false
  }
}

pure nanoseconds(digits: Str) -> Int {
  if digits == "" { 0 } else { (digits + "0".repeat(9 - digits.byte_len())?) as Int }
}

# Seconds in field 1 and nanoseconds in field 2.
pure time_message(name: Str, seconds: Int, nanos: Int) -> typed.Message {
  var fields: Map[Int, typed.Value] = {}
  if seconds != 0 { fields[1] = .Scalar(.Number(seconds)) }
  if nanos != 0 { fields[2] = .Scalar(.Number(nanos)) }
  typed.Message(type_name: f"{PACKAGE}{name}", fields:, unknown: [])
}

pure days_in(year: Int, month: Int) -> Int {
  if month == 2 {
    let is_leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
    return if is_leap { 29 } else { 28 }
  }

  if month in [4, 6, 9, 11] { 30 } else { 31 }
}

# RFC 3339 with capital T and Z. The days follow Howard Hinnant's days_from_civil.
pure read_timestamp(text: Str) -> Result[typed.Message, JsonError] {
  return bad("Timestamp", text) unless TIME.matches(text)

  let parts = TIME.captures(text)
  let year = int_of(parts[1])
  let month = int_of(parts[2])
  let day = int_of(parts[3])
  let hour = int_of(parts[4])
  let minute = int_of(parts[5])
  let second = int_of(parts[6])
  let has_date = year > 0 and month >= 1 and month <= 12 and day >= 1 and day <= days_in(year, month)
  return bad("Timestamp", text) when ! has_date or hour > 23 or minute > 59 or second > 59

  var offset = 0
  if parts[8] != "" {
    let hours = int_of(parts[9])
    let minutes = int_of(parts[10])
    return bad("Timestamp", text) when hours > 23 or minutes > 59

    offset = hours * 3600 + minutes * 60
    if parts[8] == "-" { offset = -offset }
  }

  let shifted = if month < 3 { year - 1 } else { year }
  let year_day = (153 * (if month < 3 { month + 9 } else { month - 3 }) + 2) / 5 + day - 1
  let days = shifted * 365 + shifted / 4 - shifted / 100 + shifted / 400 + year_day - 306
  let seconds = days * DAY + hour * 3600 + minute * 60 + second - offset - EPOCH
  return bad("Timestamp", text) when seconds < -EPOCH or seconds > LAST_SECOND

  Ok(time_message("Timestamp", seconds, nanoseconds(parts[7])))
}

pure read_duration(text: Str) -> Result[typed.Message, JsonError] {
  return bad("Duration", text) unless SPAN.matches(text)

  let parts = SPAN.captures(text)
  let seconds = int_of(parts[2])
  let nanos = nanoseconds(parts[3])
  return bad("Duration", text) when seconds > MAX_DURATION

  Ok(
    if parts[1] == "-" {
      time_message("Duration", -seconds, -nanos)
    } else {
      time_message("Duration", seconds, nanos)
    },
  )
}

pure read_mask(text: Str) -> Result[typed.Message, JsonError] {
  var fields: Map[Int, typed.Value] = {}
  if text != "" {
    let paths: List[typed.Value] = collect {
      for path in text.split(",") {
        let is_path = MASK_PATH.matches(path) and path.find("_") == null
        fail .BadValue(type_name: "google.protobuf.FieldMask", detail: f"path '{path}'") unless is_path
        yield .Scalar(.Text(snake_case(path)))
      }
    }
    fields[1] = .Items(paths)
  }

  Ok(typed.Message(type_name: "google.protobuf.FieldMask", fields:, unknown: []))
}

# The member of a google.protobuf.Value that holds a JSON value.
pure read_any_value(reader: Reader, name: Str, node: jsontext.Node, depth: Int) -> Result[typed.Message, JsonError] {
  let own = lift(typed.type_of(reader.pool, name))?
  let number = match node {
    jsontext.Nothing => 1,
    jsontext.Number(_) => 2,
    jsontext.Text(_) => 3,
    jsontext.Flag(_) => 4,
    jsontext.Object(_) => 5,
    jsontext.Items(_) => 6,
  }
  var fields: Map[Int, typed.Value] = {}
  if let value = read_single(reader, own.fields[number], node, depth)? { fields[number] = value }
  Ok(typed.Message(type_name: name, fields:, unknown: []))
}

# The message inside an Any is written on the wire at once.
pure read_any(reader: Reader, members: List[jsontext.Member], depth: Int) -> Result[typed.Message, JsonError] {
  var fields: Map[Int, typed.Value] = {}
  if ! members.is_empty() {
    var url: Str? = null
    var special: jsontext.Node? = null
    for member in members {
      if member.name == "@type" {
        if let .Text(text) = member.value { url = text }
      }

      if member.name == "value" { special = member.value }
    }

    guard let found = url else { return bad("Any", "no @type") }
    let name = type_in_url(found)?
    let others = [member for member in members if member.name != "@type"]
    var inner = typed.Message(type_name: name, fields: {}, unknown: [])
    if form_of(name) == Plain {
      inner = read_fields(reader, name, others, depth + 1)?
    } else {
      guard let node = special else { return bad("Any", "no value") }
      return bad("Any", "members besides value") when others.len() > 1 and ! reader.ignore_unknown

      inner = read_message(reader, name, node, depth + 1)?
    }

    let limits = {...reader.limits, max_depth: reader.limits.max_depth - depth - 1}
    let body = lift(typed.encode(reader.pool, inner, limits:))?
    fields[1] = .Scalar(.Text(found))
    if ! body.is_empty() { fields[2] = .Scalar(.Blob(body)) }
  }

  Ok(typed.Message(type_name: "google.protobuf.Any", fields:, unknown: []))
}

# A message whose JSON stands for its only field.
pure read_only(reader: Reader, name: Str, node: jsontext.Node, depth: Int) -> Result[typed.Message, JsonError] {
  let field = lift(typed.type_of(reader.pool, name))?.fields[1]
  let value = match form_of(name) {
    Struct => read_map(reader, field, node, depth)?,
    ListValue => read_list(reader, field, node, depth)?,
    else => read_single(reader, field, node, depth)?,
  }
  var fields: Map[Int, typed.Value] = {}
  if let found = value {
    fields[1] = found unless is_absent(field, found)
  }

  Ok(typed.Message(type_name: name, fields:, unknown: []))
}

pure read_message(reader: Reader, name: Str, node: jsontext.Node, depth: Int) -> Result[typed.Message, JsonError] {
  fail .TooDeep(limit: reader.limits.max_depth) when depth > reader.limits.max_depth
  match form_of(name) {
    Value => read_any_value(reader, name, node, depth)
    Struct | ListValue | Wrapper => read_only(reader, name, node, depth)
    Plain => if let .Object(members) = node { read_fields(reader, name, members, depth) } else { not_json(name) }
    Packed => if let .Object(members) = node { read_any(reader, members, depth) } else { not_json(name) }
    Timestamp => if let .Text(text) = node { read_timestamp(text) } else { not_json(name) }
    Span => if let .Text(text) = node { read_duration(text) } else { not_json(name) }
    FieldMask => if let .Text(text) = node { read_mask(text) } else { not_json(name) }
  }
}

pure not_json(name: Str) -> Result[typed.Message, JsonError] {
  Err(.BadValue(type_name: name, detail: "wrong JSON type"))
}

## Read `text` as message type `name`. With `ignore_unknown`, members and enum
## names that the type does not have are passed over instead of refused.
export pure decode(
  pool: schema.Pool,
  name: Str,
  text: Str,
  ignore_unknown = false,
  limits: typed.Limits = typed.DEFAULT_LIMITS,
) -> Result[typed.Message, JsonError] {
  fail .TooLarge(limit: limits.max_bytes) when text.byte_len() > limits.max_bytes
  let _ = lift(typed.type_of(pool, name))?
  # A message in a list takes two brackets for one level.
  match jsontext.parse(text, max_depth: 2 * limits.max_depth + 2) {
    Ok(node) => {
      let item = read_message(Reader(pool:, ignore_unknown:, limits:), name, node, 0)?
      lift(typed.check_required(pool, item))
      Ok(item)
    }
    Err(error) => Err(.Syntax(error:))
  }
}
