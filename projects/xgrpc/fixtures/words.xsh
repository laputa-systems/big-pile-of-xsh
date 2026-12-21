use xgrpc.wire

cli main() [error] {
  for i in range(4096) {
    let hi = i * 2654435761 % 4294967296
    let lo = (i * 2246822519 + 1) % 4294967296
    let raw = wire.encode_varint(hi, lo)?
    let decoded = wire.decode_varint(raw)?
    assert decoded.hi == hi and decoded.lo == lo and decoded.size == raw.len()
    let value = wire.varint_to_int64(hi, lo)?
    let pair = wire.zigzag64_encode(value)?
    assert wire.zigzag64(pair.hi, pair.lo)? == value
    let zigzag = wire.encode_varint(pair.hi, pair.lo)?
    print f"{raw.hex()} {zigzag.hex()}"
  }
}
