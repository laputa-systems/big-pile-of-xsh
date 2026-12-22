##! Runs every exported function without parameters, in export order, on one
##! instance, and prints the results in WABT's format.
##! Usage: xsh src/run.xsh <module.wasm>
##! For controlled fixtures only. Each call gets ten million instructions.

use decode
use interp
use report

cli main(module: Path) [fs, error] {
  if let Ok(m) = decode.decode(module.read_bytes()?) {
    if let Ok(started) = interp.instantiate(m) {
      var instance = started
      for item in m.exports {
        if item.kind == .Func and m.types[m.func_types[item.index]].params.is_empty() {
          let result = interp.invoke(instance, item.index, [], 10000000)
          instance = {...instance, memory: result.memory}
          print report.line(item.name, result)
        }
      }
    } else {
      fail "module rejected"
    }
  } else {
    fail "module did not decode"
  }
}
