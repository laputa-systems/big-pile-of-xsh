use src.pg

test only_minus_one_means_null {
  let invalid = bytes.from_ints([0, 1, 255, 255, 255, 254])?
  assert pg.parse_data_row(invalid, 1) is Err(_)
}

test reject_extra_row_bytes {
  let data = bytes.from_ints([0, 1, 0, 0, 0, 0, 42])?
  assert pg.parse_data_row(data, 1) is Err(_)
  assert pg.parse_row_description(bytes.from_ints([0, 0, 42])?) is Err(_)
}

test strict_ready_status {
  assert pg.status_char(b"I") == Ok(pg.Idle)
  assert pg.status_char(b"T") == Ok(pg.InTransaction)
  assert pg.status_char(b"E") == Ok(pg.FailedTransaction)
  assert pg.status_char(b"X") is Err(_)
  assert pg.status_char(b"IT") is Err(_)
}

test extended_rejects_invalid_text_and_excess_payload {
  assert pg.parse_message("SELECT 1\0SELECT 2") is Err(_)
  assert pg.bind_message(["x\0y"]) is Err(_)
  let half = b"z".repeat(8388608)?.utf8()?
  assert pg.bind_message([half, half]) is Err(_)
  let remainder = b"z".repeat(8388592)?.utf8()?
  let frame = pg.bind_message([half, remainder])?
  assert frame.len() == 16777221
  assert frame[..5].hex() == "4201000004"
  assert pg.bind_message([half, remainder + "z"]) is Err(_)
}

test extended_message_encoding {
  assert pg.parse_message("SELECT 1")?.hex() == "50000000100053454c4543542031000000"
  assert pg.parse_message("SELECT $1::text AS value")?.hex() == "50000000200053454c4543542024313a3a746578742041532076616c7565000000"
  assert pg.bind_message([null])?.hex() == "4200000010000000000001ffffffff0000"
  assert pg.bind_message(["a"])?.hex() == "420000001100000000000100000001610000"
  assert pg.bind_message([""])?.hex() == "4200000010000000000001000000000000"
  assert pg.describe_portal_message()?.hex() == "44000000065000"
  assert pg.execute_message(2)?.hex() == "45000000090000000002"
  assert pg.sync_message()?.hex() == "5300000004"
  assert pg.i32_signed_bytes(-1)?.hex() == "ffffffff"
  assert pg.i32_signed_bytes(-2147483648)?.hex() == "80000000"
  assert pg.i32_signed_bytes(2147483648) is Err(_)
  assert pg.execute_message(-1) is Err(_)
  assert pg.execute_message(2147483648) is Err(_)
}

test signed_and_unsigned_fields {
  let raw = bytes.from_ints([0, 255, 255, 255, 255])?
  assert pg.be16_at(raw, 1)? == 65535
  assert pg.be16_signed_at(raw, 1)? == -1
  assert pg.be32_at(raw, 1)? == 4294967295
  assert pg.be32_signed_at(raw, 1)? == -1
  assert pg.be16_signed_at(raw, -1) is Err(_)
  assert pg.be32_signed_at(raw, 2) is Err(_)
}
