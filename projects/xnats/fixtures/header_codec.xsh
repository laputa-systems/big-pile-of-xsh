##! Decodes header blocks and encodes them again, one in hex on each line of
##! stdin, for the comparison with nats.go in oracle/session_test.go.
use headers

pure from_hex(text: Str) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.pack_be(f"0x{text.byte_slice(i * 2, 2)}" as Int, 1)? for i in range(text.byte_len() / 2)]))
}

pure hex(text: Str) -> Str {
  bytes.from_text(text).hex()
}

cli main() [error, io] {
  loop {
    let line = io.stdin_line()?
    break when line.is_empty()
    if let Ok(got) = headers.decode(from_hex(line)?) {
      let fields = [f"{hex(field.name)}={hex(field.value)}" for field in got.fields].join(",")
      let again = if let Ok(block) = headers.encode(got.fields) { block.hex() } else { "bad" }
      print f"{hex(got.status)};{hex(got.description)};{fields};{again}"
    } else {
      print "error"
    }
  }
}
