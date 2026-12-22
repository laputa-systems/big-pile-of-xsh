use decode
use validate

const DIGITS = "0123456789abcdef"

pure module_bytes(hex: Str) -> Result[Bytes, Error] {
  let digits = [DIGITS.find(c) ?? -1 for c in hex]
  bytes.from_ints([digits[i * 2] * 16 + digits[i * 2 + 1] for i in range(digits.len() / 2)])
}

pure accepted(data: Bytes) -> Bool {
  if let Ok(m) = decode.decode(data) { validate.validate_module(m) is Ok(_) } else { false }
}

# reference/malformed.sh takes each verdict from WABT; this test needs no WABT.
test raw_modules_get_the_recorded_verdict { |ctx|
  let rows = (ctx.core_dir / p"reference/malformed.txt").read_lines()?
  assert rows.len() == 152
  for row in rows {
    let fields = row.split(" ")
    assert fields[0] in ["valid", "invalid", "refused"], fields[1]
    assert accepted(module_bytes(fields[2..].join(""))?) == (fields[0] == "valid"), fields[1]
  }
}

pure bodies(count: Int) -> Result[Bytes, Error] {
  # `count` functions of type [] -> [], each declaring 50,000 locals in one group.
  let body = b"\x06\x01\xd0\x86\x03\x7f\x0b"
  let code = bytes.concat([bytes.from_ints([count])?, @[body for _ in range(count)]])
  let functions = bytes.from_ints([3, count + 1, count, @[0 for _ in range(count)]])?
  Ok(
    bytes.concat(
      [
        b"\0asm\x01\0\0\0\x01\x04\x01`\0\0",
        functions,
        bytes.from_ints([10, code.len() + 128 - 128 * (code.len() / 128), code.len() / 128])?,
        code,
      ],
    ),
  )
}

test locals_are_bounded_over_the_module {
  assert accepted(bodies(20)?)
  assert decode.decode(bodies(21)?) == Err(decode.TooManyLocals(1050000))
}
