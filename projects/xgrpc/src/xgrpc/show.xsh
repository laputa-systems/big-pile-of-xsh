##! Compact text of a typed message, for logs and for comparing decoders.
##! `{1=5;2=[s61,s62];3={};?c0b80201}` has fields by ascending number and
##! ends with the unknown bytes. Text and bytes are hex after `s` and `b`,
##! unsigned integers 16 hex digits after `u`, floats their binary64 bits
##! after `d`, enums numbers after `e` and maps `<key:value,...>`.

use bytes
use xgrpc.message
use xgrpc.typed

pure word(n: Int) -> Str {
  bytes.pack_be(n, 4)?.hex()
}

pure real(f: Float) -> Str {
  return "nan" when f != f

  let raw = bytes.pack_float(f, "binary64", "big")?
  f"d{raw.hex()}"
}

# One scalar in the notation that the Go side also prints.
pure scalar(value: message.Value) -> Str {
  match value {
    message.Number(n) => f"{n}"
    message.Unsigned(hi, lo) => f"u{word(hi)}{word(lo)}"
    message.Real(f) => real(f)
    message.Flag(b) => if b { "true" } else { "false" }
    message.Text(s) => f"s{bytes.from_text(s).hex()}"
    message.Blob(b) => f"b{b.hex()}"
    message.EnumValue(n) => f"e{n}"
    else => "?"
  }
}

## The text of one message.
export pure text(item: typed.Message) -> Str {
  let fields = [f"{key}={shown(value)};" for {key, value} in item.fields]
  let unknown = if item.unknown.is_empty() { "" } else { f"?{bytes.concat(item.unknown).hex()}" }
  "{" + fields.join("") + unknown + "}"
}

# A whole value. Map entries follow the order of their key text.
pure shown(value: typed.Value) -> Str {
  match value {
    typed.Scalar(item) => scalar(item)
    typed.Node(item) => text(item)
    typed.Items(items) => f"[{[shown(item) for item in items].join(",")}]"
    typed.Dict(entries) => f"<{[f"{scalar(pair.key)}:{shown(pair.value)}" for pair in entries.values()].join(",")}>"
  }
}
