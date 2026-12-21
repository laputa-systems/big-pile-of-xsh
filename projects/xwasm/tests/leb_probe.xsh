use leb

test leb_u_basic {
  let d = bytes.from_ints([229, 142, 38])?
  if let Ok(r) = leb.decode_u(d, 0) {
    assert r.value == 624485
    assert r.next == 3
  } else {
    assert false
  }
}

test leb_u_zero {
  let d = bytes.from_ints([0])?
  if let Ok(r) = leb.decode_u(d, 0) {
    assert r.value == 0
    assert r.next == 1
  } else {
    assert false
  }
}

test leb_s_basic {
  let d = bytes.from_ints([192, 187, 120])?
  if let Ok(r) = leb.decode_s(d, 0) {
    assert r.value == -123456
    assert r.next == 3
  } else {
    assert false
  }
}

test leb_s_neg_one {
  let d = bytes.from_ints([127])?
  if let Ok(r) = leb.decode_s(d, 0) {
    assert r.value == -1
  } else {
    assert false
  }
}

test leb_truncated {
  let d = bytes.from_ints([128])?
  match leb.decode_u(d, 0) {
    Ok(_) => assert false
    Err(.Truncated) => assert true
  }
}

test leb_encode_roundtrip {
  if let Ok(b) = leb.encode_u(624485) {
    assert b.len() == 3
  } else {
    assert false
  }

  if let Ok(b) = leb.encode_s(-123456) {
    if let Ok(r) = leb.decode_s(b, 0) {
      assert r.value == -123456
    } else {
      assert false
    }
  } else {
    assert false
  }
}

test signed_tenth_byte_must_extend_bit_63 {
  for last in [1, 63, 64, 126, 128, 255] {
    let data = bytes.from_ints([128, 128, 128, 128, 128, 128, 128, 128, 128, last])?
    assert leb.decode_s(data, 0) == Err(leb.Overflow(63))
  }
}
