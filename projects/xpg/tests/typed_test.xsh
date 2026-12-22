use src.pg

use src.typed

# Offline checks of the binary codecs. The hex values are the output of
# numeric_send, float8send, int8send and int2send on the pinned 20devel server:
# SELECT encode(numeric_send('1.500'), 'hex').
type Golden = {text: Str, hex: Str, back: Str}

const NUMERICS: List[Golden] = [
  {
    text: "0",
    hex: "0000000000000000",
    back: "0",
  },
  {
    text: "0.00",
    hex: "0000000000000002",
    back: "0.00",
  },
  {
    text: "-0.0",
    hex: "0000000000000001",
    back: "0.0",
  },
  {
    text: "1",
    hex: "00010000000000000001",
    back: "1",
  },
  {
    text: "-1",
    hex: "00010000400000000001",
    back: "-1",
  },
  {
    text: "10000",
    hex: "00010001000000000001",
    back: "10000",
  },
  {
    text: "100000000",
    hex: "00010002000000000001",
    back: "100000000",
  },
  {
    text: "+42",
    hex: "0001000000000000002a",
    back: "42",
  },
  {
    text: "007.10",
    hex: "0002000000000002000703e8",
    back: "7.10",
  },
  {
    text: "1.500",
    hex: "000200000000000300011388",
    back: "1.500",
  },
  {
    text: "0.0001",
    hex: "0001ffff000000040001",
    back: "0.0001",
  },
  {
    text: "0.00001",
    hex: "0001fffe0000000503e8",
    back: "0.00001",
  },
  {
    text: "-12345.6700",
    hex: "0003000140000004000109291a2c",
    back: "-12345.6700",
  },
  {
    text: "99999999.9999",
    hex: "0003000100000004270f270f270f",
    back: "99999999.9999",
  },
  {
    text: "9223372036854775808",
    hex: "0005000400000000039a0d2c0170156516b0",
    back: "9223372036854775808",
  },
  {
    text: "123456789012345678901234567890.12345",
    hex: "000a000700000005000c0d801ed204d2162e23340d801ed204d21388",
    back: "123456789012345678901234567890.12345",
  },
  {
    text: "NaN",
    hex: "00000000c0000000",
    back: "NaN",
  },
  {
    text: "Infinity",
    hex: "00000000d0000020",
    back: "Infinity",
  },
  {
    text: "-Infinity",
    hex: "00000000f0000020",
    back: "-Infinity",
  },
]

pure raw(...values: List[Int]) -> Result[Bytes, Error] {
  bytes.from_ints(values)
}

test numeric_text_matches_the_server_bytes {
  for golden in NUMERICS {
    let data = typed.encode_numeric(golden.text)?
    assert data.hex() == golden.hex, golden.text
    assert typed.decode_numeric(data)? == golden.back, golden.text
  }
}

test numeric_text_is_strict {
  for text in ["", "+", "-", ".", ".5", "5.", "1e5", " 1", "1 ", "1_000", "0x1f", "nan", "inf", "1.2.3", "--1", "1\0"] {
    assert typed.encode_numeric(text) is Err(pg.PgError.Protocol {..}), text
  }

  let long = "9".repeat(131072)?
  assert typed.decode_numeric(typed.encode_numeric(long)?)? == long
  assert typed.encode_numeric(long + "9") is Err(_)
  let fine = "0." + "0".repeat(16382)? + "1"
  assert typed.decode_numeric(typed.encode_numeric(fine)?)? == fine
  assert typed.encode_numeric(fine + "0") is Err(_)
}

test malformed_numeric_bytes_are_rejected {
  let bad = [
    raw(0, 1, 0, 0, 0, 0, 0)?,
    raw(0, 1, 0, 0, 0, 0, 0, 0)?,
    raw(0, 0, 0, 0, 0, 0, 0, 0, 0)?,
    raw(0, 1, 0, 0, 0, 0, 0, 0, 39, 16)?,
    raw(0, 1, 0, 0, 1, 0, 0, 0, 0, 1)?,
    raw(0, 1, 0, 0, 0, 0, 64, 0, 0, 1)?,
    raw(0, 2, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1)?,
    raw(0, 2, 0, 0, 0, 0, 0, 1, 0, 1, 0, 1)?,
  ]
  for data in bad { assert typed.decode_numeric(data) is Err(pg.PgError.Protocol {..}), data.hex() }
}

test integers_floats_and_bools_have_fixed_widths {
  assert typed.encode_value(typed.OID_INT2, .Int2(-2))? == raw(255, 254)?
  assert typed.encode_value(pg.OID_INT8, .Int8(-2))? == raw(255, 255, 255, 255, 255, 255, 255, 254)?
  assert typed.encode_value(pg.OID_FLOAT8, .Float8(-1.5))? == raw(191, 248, 0, 0, 0, 0, 0, 0)?
  assert typed.encode_value(typed.OID_INT2, .Int2(32768)) is Err(_)
  assert typed.encode_value(pg.OID_INT4, .Int4(-2147483649)) is Err(_)
  for oid in [pg.OID_BOOL, typed.OID_INT2, pg.OID_INT4, pg.OID_INT8, pg.OID_FLOAT8] {
    assert typed.decode_value(oid, b"") is Err(pg.PgError.Protocol {..})
    assert typed.decode_value(oid, b"123456789") is Err(pg.PgError.Protocol {..})
  }

  assert typed.decode_value(pg.OID_BOOL, raw(2)?) is Err(_)
}

test null_is_not_empty_and_types_must_match {
  assert typed.encode_value(pg.OID_TEXT, typed.SqlNull)? == null
  assert typed.encode_value(pg.OID_TEXT, .Text(""))? == b""
  assert typed.encode_value(typed.OID_BYTEA, .Bytea(b""))? == b""
  assert typed.encode_value(pg.OID_TEXT, .Bytea(b"")) is Err(_)
  assert typed.encode_value(pg.OID_INT8, .Int4(1)) is Err(_)
  assert typed.encode_value(pg.OID_TEXT, .Text("a\0")) is Err(_)
  assert typed.decode_value(pg.OID_TEXT, raw(255)?) is Err(_)
  assert typed.decode_value(1184, b"12345678") is Err(_)
}
