##! xwasm inspector: decode and summarize a WebAssembly module.
##! Usage: xsh src/main.xsh <module.wasm>
##! Prints section counts and exports, then `valid`, `invalid` or the unsupported
##! feature that stopped the check. No execution is performed.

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
      for item in m.exports { print f"export {item.name} index={item.index}" }

      for custom in m.customs { print f"custom {custom.name} {custom.content.len()} bytes" }

      match validate.validate_module(m) {
        Ok(_) => print "valid"
        Err(e) => if let feature = validate.unsupported(e) { print f"unsupported: {feature}" } else { print "invalid" }
      }
    }
    Err(e) => if let feature = decode.unsupported(e) { print f"unsupported: {feature}" } else { print "decode error" }
  }
}
