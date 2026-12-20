##! xwasm inspector: decode and summarize a WebAssembly module.
##! Usage: xsh src/main.xsh <module.wasm>
##! Prints section counts and exports. No execution is performed.

use decode
use validate

cli main(path: Path) [fs, error] {
  let data = path.read_bytes()?
  match decode.decode(data) {
    Ok(m) => {
      print f"types: {m.types.len()}"
      print f"functions: {m.func_types.len()}"
      print f"memories: {m.memories.len()}"
      print f"bodies: {m.bodies.len()}"
      print f"exports: {m.exports.len()}"
      var i: Int = 0
      while i < m.exports.len() {
        print f"export {m.exports[i].name} index={m.exports[i].index}"
        i = i + 1
      }

      match validate.validate_module(m) {
        Ok(_) => print "valid"
        Err(_) => print "invalid"
      }
    }
    Err(_) => print "decode error"
  }
}
