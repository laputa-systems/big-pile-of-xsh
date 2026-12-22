##! Writes each module of a corpus of hexadecimal bytes to a file and prints
##! whether the decoder and validator accept it.
##! Usage: xsh reference/malformed.xsh CORPUS DIRECTORY, with src on the module path.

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

cli main(corpus: Path, directory: Path) [fs, error] {
  for line in corpus.read_lines()? {
    let fields = line.split(" ")
    let data = module_bytes(fields[2..].join(""))?
    (directory / f"{fields[1]}.wasm").write(data)
    let verdict = if accepted(data) { "accepted" } else { "rejected" }
    print f"{fields[1]} {verdict}"
  }
}
