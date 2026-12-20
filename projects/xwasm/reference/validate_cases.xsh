use decode
use validate

cli main(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let parts = line.split(" ")
    let data = Path.parse_bytes(bytes.from_text(parts[1]))?.read_bytes()?
    if let Ok(m) = decode.decode(data) {
      let accepted = validate.validate_module(m) is Ok(_)
      assert accepted == (parts[0] == "valid"), line
    } else {
      fail f"decode failed: {line}"
    }
  }
}
