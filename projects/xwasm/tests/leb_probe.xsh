use leb

test leb_u_basic { |ctx|
  let d = bytes.from_ints([229, 142, 38])?
  match leb.decode_u(d, 0) {
    Ok(r) => {
      assert r.value == 624485
      assert r.next == 3
    }
    else => assert false
  }
}

test leb_u_zero { |ctx|
  let d = bytes.from_ints([0])?
  match leb.decode_u(d, 0) {
    Ok(r) => {
      assert r.value == 0
      assert r.next == 1
    }
    else => assert false
  }
}

test leb_s_basic { |ctx|
  let d = bytes.from_ints([192, 187, 120])?
  match leb.decode_s(d, 0) {
    Ok(r) => {
      assert r.value == -123456
      assert r.next == 3
    }
    else => assert false
  }
}

test leb_s_neg_one { |ctx|
  let d = bytes.from_ints([127])?
  match leb.decode_s(d, 0) {
    Ok(r) => assert r.value == -1
    else => assert false
  }
}

test leb_truncated { |ctx|
  let d = bytes.from_ints([128])?
  match leb.decode_u(d, 0) {
    Ok(_) => assert false
    Err(leb.Truncated) => assert true
  }
}

test leb_encode_roundtrip { |ctx|
  match leb.encode_u(624485) {
    Ok(b) => assert b.len() == 3
    else => assert false
  }

  match leb.encode_s(-123456) {
    Ok(b) => {
      match leb.decode_s(b, 0) {
        Ok(r) => assert r.value == -123456
        else => assert false
      }
    }
    else => assert false
  }
}
