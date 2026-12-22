##! Prints the unsupported feature xwasm names for each module of a corpus, or `-`.
##! Usage: xsh reference/features.xsh CORPUS DIRECTORY, with src on the module path.
##! Each row is VERDICT|NAME|FEATURE|HEX; the module is written to DIRECTORY/NAME.wasm.

use decode
use validate

const DIGITS = "0123456789abcdef"

pure module_bytes(hex: Str) -> Result[Bytes, Error] {
  let digits = [DIGITS.find(c) ?? -1 for c in hex.split(" ").join("")]
  bytes.from_ints([digits[i * 2] * 16 + digits[i * 2 + 1] for i in range(digits.len() / 2)])
}

pure feature(data: Bytes) -> Str {
  match decode.decode(data) {
    Ok(m) => {
      match validate.validate_module(m) {
        Ok(_) => "accepted"
        Err(e) => validate.unsupported(e) ?? "-"
      }
    }
    Err(e) => decode.unsupported(e) ?? "-"
  }
}

cli main(corpus: Path, directory: Path) [fs, error] {
  for line in corpus.read_lines()? {
    let fields = line.split("|")
    let data = module_bytes(fields[3])?
    (directory / f"{fields[1]}.wasm").write(data)
    print f"{fields[1]}|{feature(data)}"
  }
}
