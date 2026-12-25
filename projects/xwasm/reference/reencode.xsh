##! Decodes modules and writes each one xwasm accepts again to a directory, custom sections
##! included. A copy has to decode to the same module.
##! Usage: xsh reference/reencode.xsh DIRECTORY MODULE..., with src on the module path.

use decode
use encode
use validate

cli main(directory: Path, ...files: List[Path]) [fs, error] {
  for file in files {
    guard let module = decode.decode(file.read_bytes()?) else { continue }
    continue when validate.validate_module(module) is Err(_)

    guard let copy = encode.encode(module) else { fail f"{file} is not encoded" }
    guard let again = decode.decode(copy) else { fail f"the copy of {file} is not read" }
    assert again == module, f"{file}"
    (directory / file.name()).write(copy)
  }
}
