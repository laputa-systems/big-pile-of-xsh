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
  assert typed.decode_value(1186, b"1234567812345678") is Err(_)
}

type Sent = {oid: Int, value: typed.PgValue, hex: Str}

# Output of date_send, timestamp_send, float4send, uuid_send, json_send,
# jsonb_send and array_send on the pinned server.
test values_match_the_server_bytes {
  let sent: List[Sent] = [
    Sent(1082, .Date(.At(9852)), "0000267c"),
    Sent(1082, .Date(typed.NegativeInfinity), "80000000"),
    Sent(1082, .Date(typed.Infinity), "7fffffff"),
    Sent(1082, .Date(.At(-2451545)), "ffda97a7"),
    Sent(1082, .Date(.At(2145031948)), "7fda970c"),
    Sent(1114, .Timestamp(.At(-1)), "ffffffffffffffff"),
    Sent(1114, .Timestamp(typed.NegativeInfinity), "8000000000000000"),
    Sent(1184, .Timestamptz(typed.Infinity), "7fffffffffffffff"),
    Sent(1114, .Timestamp(.At(9223371331199999999)), "7fffff5bb3b29fff"),
    Sent(1184, .Timestamptz(.At(-211813488000000000)), "fd0f7cc1411fa000"),
    Sent(700, .Float4(3.4028234663852886e38), "7f7fffff"),
    Sent(700, .Float4(1.401298464324817e-45), "00000001"),
    Sent(700, .Float4(1.0 / 0.0), "7f800000"),
    Sent(2950, .Uuid("80123456-789a-bcde-f012-3456789abcde"), "80123456789abcdef0123456789abcde"),
    Sent(114, .Json(" [1]"), "205b315d"),
    Sent(3802, .Jsonb("[1]"), "015b315d"),
    Sent(1007, .Array([]), "000000000000000000000017"),
    Sent(
      1007,
      .Array([.Int4(1), typed.SqlNull, .Int4(-3)]),
      "00000001000000010000001700000003000000010000000400000001ffffffff00000004fffffffd",
    ),
    Sent(
      1009,
      .Array([.Text(""), typed.SqlNull]),
      "000000010000000100000019000000020000000100000000ffffffff",
    ),
  ]
  for {oid, value, hex} in sent {
    let data = typed.encode_value(oid, value)? ?? b""
    assert data.hex() == hex
    assert typed.decode_value(oid, data)? == value, hex
  }

  assert (typed.encode_value(700, .Float4(0.1))? ?? b"").hex() == "3dcccccd"
  assert (typed.encode_value(700, .Float4(-0.0))? ?? b"").hex() == "80000000"
  assert (typed.encode_value(700, .Float4(0.0 / 0.0))? ?? b"").hex() == "7fc00000"
}

pure words(...values: List[Int]) -> Result[Bytes, Error] {
  bytes.concat([bytes.pack_signed(value, 4, "big")? for value in values])
}

test values_outside_the_type_are_rejected {
  for day in [-2451546, 2145031949, 2147483647] {
    assert typed.encode_value(1082, .Date(.At(day))) is Err(pg.PgError.Protocol {..})
  }

  assert typed.decode_value(1082, words(-2451546)?) is Err(pg.PgError.Protocol {..})
  assert typed.decode_value(1114, words(2147483647, -2)?) is Err(pg.PgError.Protocol {..})
  for number in [3.5e38, 1e-46, 1e300] {
    assert typed.encode_value(700, .Float4(number)) is Err(pg.PgError.Protocol {..}), f"{number}"
    assert typed.encode_value(700, .Float4(-number)) is Err(pg.PgError.Protocol {..}), f"-{number}"
  }

  assert typed.decode_value(2950, b"short") is Err(pg.PgError.Protocol {..})
  assert typed.decode_value(3802, b"") is Err(pg.PgError.Protocol {..})
  assert typed.decode_value(3802, b"\x02[1]") is Err(pg.PgError.Protocol {..})
  assert typed.encode_value(1007, .Array([.Array([])])) is Err(pg.PgError.Protocol {..})
  assert typed.encode_value(23, .Array([])) is Err(pg.PgError.Protocol {..})
}

test malformed_and_unsupported_arrays_are_rejected {
  for data in [
    b"",
    words(0, 0)?,
    words(0, 0, 25)?,
    words(0, 0, 23, 1)?,
    words(1, 0, 23)?,
    # array_recv takes only 0 or 1 as the word that says whether NULLs follow.
    words(0, 2, 23)?,
    words(1, 255, 23, 1, 1, 4, 7)?,
    words(1, -1, 23, 1, 1, 4, 7)?,
    words(1, 0, 25, 1, 1, 4, 7)?,
    words(1, 0, 23, 2, 1, 4, 7)?,
    words(1, 0, 23, 0, 1)?,
    words(1, 0, 23, -1, 1, 4, 7)?,
    words(1, 0, 23, 2147483647, 1, 4, 7)?,
    words(1, 0, 23, 1, 1, 8, 7)?,
    words(1, 0, 23, 1, 1, -2, 7)?,
    words(1, 0, 23, 1, 1, 4, 7, 7)?,
    # '[0:1]={1,2}' and '{{1},{2}}' from the server.
    words(1, 0, 23, 2, 0, 4, 1, 4, 2)?,
    words(2, 0, 23, 2, 1, 1, 1, 4, 1, 4, 2)?,
  ] {
    assert typed.decode_value(1007, data) is Err(pg.PgError.Protocol {..}), data.hex()
  }
}

test an_array_without_null_may_carry_the_null_flag {
  # The server sends this for ('{7,NULL}'::int4[])[1:1].
  assert typed.decode_value(1007, words(1, 1, 23, 1, 1, 4, 7)?)? == typed.Array([.Int4(7)])
}

test startup_text_cannot_hold_a_nul {
  assert pg.startup_message("u", "d")?.hex() == "0000001b0003000075736572007500646174616261736500640000"
  for {user, database, settings} in [
    {user: "u\0options\0x", database: "d", settings: []},
    {user: "u", database: "d\0", settings: []},
    {user: "u", database: "d", settings: ["application_name", "a\0b"]},
  ] {
    assert pg.startup_message(user, database, settings:) is Err(pg.PgError.Protocol {..})
  }
}

test cancel_request_and_key_data {
  assert pg.cancel_message(424242, -2)?.hex() == "0000001004d2162e00067932fffffffe"
  assert pg.parse_backend_key_data(words(7, -2)?)? == pg.KeyData(pid: 7, key: -2)
  for data in [words(7)?, words(7, 1, 1)?] {
    assert pg.parse_backend_key_data(data) is Err(pg.PgError.Protocol {..})
  }
}

test password_requests_are_refused {
  for code in [3, 5, 7, 9, 10, 11, 12] { assert pg.parse_authentication(words(code)?) is Err(pg.PgError.Auth {..}) }
}
