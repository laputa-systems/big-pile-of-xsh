##! Builds a module with COUNT types, exports, globals or instructions and decodes it,
##! so that the cost of a longer list can be measured (PARITY.md).
##! Usage: xsh fixtures/decode_work.xsh types|exports|globals|instructions COUNT [--then build|validate]

use decode
use leb
use validate

pure number(value: Int) -> Bytes {
  if let Ok(raw) = leb.encode_u(value) { raw } else { b"" }
}

pure section(id: Int, count: Int, items: Bytes) -> Result[Bytes, Error] {
  let payload = bytes.concat([number(count), items])
  Ok(bytes.concat([bytes.from_ints([id])?, number(payload.len()), payload]))
}

pure build(kind: Str, count: Int) -> Result[Bytes, Error] {
  let types = if kind == "types" { count } else { 1 }
  let exports = if kind == "exports" { count } else { 0 }
  let globals = if kind == "globals" { count } else { 0 }
  let nops = if kind == "instructions" { count } else { 0 }
  # Names have five digits, so every size has entries of nearly the same length.
  let entries = [
    bytes.concat([b"\x05", bytes.from_text(f"{10000 + i}"), b"\0\0"])
    for i in range(exports)
  ]
  let code = bytes.concat([b"\0", @[b"\x01" for _ in range(nops)], b"\x0b"])
  Ok(
    bytes.concat(
      [
        b"\0asm\x01\0\0\0",
        section(1, types, bytes.concat([b"`\0\0" for _ in range(types)]))?,
        section(3, 1, b"\0")?,
        section(6, globals, bytes.concat([b"\x7f\0A\0\x0b" for _ in range(globals)]))?,
        section(7, exports, bytes.concat(entries))?,
        section(10, 1, bytes.concat([number(code.len()), code]))?,
      ],
    ),
  )
}

cli main(kind: Str, count: Int, then = "") [error, io] {
  let data = build(kind, count)?
  if then == "build" {
    print f"{kind} {count}: {data.len()} bytes"
  } else if let Ok(m) = decode.decode(data) {
    let checked = then != "validate" or validate.validate_module(m) is Ok(_)
    assert checked
    print f"{kind} {count}: {m.types.len()} types, {m.exports.len()} exports, {m.globals.len()} globals, {m.bodies[0].instrs.len()} instructions"
  } else {
    fail "did not decode"
  }
}
