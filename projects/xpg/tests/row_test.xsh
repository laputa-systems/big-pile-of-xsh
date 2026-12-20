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
  assert pg.status_char(b"I") is Ok("I")
  assert pg.status_char(b"T") is Ok("T")
  assert pg.status_char(b"E") is Ok("E")
  assert pg.status_char(b"X") is Err(_)
  assert pg.status_char(b"IT") is Err(_)
}
