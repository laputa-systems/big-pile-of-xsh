##! Runs the `work` export of a module assembled from reference/memory_work.wat.

use decode
use interp

cli main(module: Path) [fs, error] {
  if let Ok(m) = decode.decode(module.read_bytes()?) {
    if let Ok(instance) = interp.instantiate(m) {
      let result = interp.call(instance, "work", [], 100000000)
      if let [.I64(sum)] = result.values { print f"work() => i64:{sum}" } else { fail "work trapped" }
    } else {
      fail "module rejected"
    }
  } else {
    fail "module did not decode"
  }
}
