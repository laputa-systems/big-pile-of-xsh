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
  assert rows.len() == 207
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

pure feature(data: Bytes) -> Str {
  match decode.decode(data) {
    Ok(m) => {
      match validate.validate_module(m) {
        Ok(_) => "accepted"
        Err(e) => validate.unsupported(e) ?? "-"
      }
    }
    Err(e) => decode.unsupported(e) ?? "-"
  }
}

# reference/features.sh checks with WABT which of these modules are valid.
test refused_valid_modules_name_their_feature { |ctx|
  let rows = (ctx.core_dir / p"reference/features.txt").read_lines()?
  assert rows.len() == 57
  for row in rows {
    let fields = row.split("|")
    let valid = fields[0] == "valid"
    assert valid == (fields[2] != "-"), fields[1]
    assert feature(module_bytes(fields[3].split(" ").join(""))?) == fields[2], fields[1]
  }
}

test a_global_initializer_names_only_earlier_globals {
  # Global 1 names global 0, itself, or global 2.
  for item in [
    {index: 0, error: validate.Unsupported(35)},
    {index: 1, error: validate.GlobalIndex(1)},
    {index: 2, error: validate.GlobalIndex(2)},
  ] {
    let globals = bytes.concat([b"\x7f\0A\0\x0b\x7f\0#", bytes.from_ints([item.index])?, b"\x0b\x7f\0A\0\x0b"])
    let section = bytes.concat([bytes.from_ints([6, globals.len() + 1, 3])?, globals])
    if let Ok(m) = decode.decode(bytes.concat([b"\0asm\x01\0\0\0", section])) {
      assert validate.validate_module(m) == Err(item.error), f"{item.index}"
    } else {
      fail "did not decode"
    }
  }
}
