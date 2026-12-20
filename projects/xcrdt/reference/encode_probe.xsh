##! Emit XSH-encoded Automerge change chunks as lowercase hex lines for the
##! independent Node reference check.
##! Usage: xsh reference/encode_probe.xsh chain <actor> <key> <first> <second> <timestamp>

use change

proc main(...argv: List[Str]) {
  let command = argv[0]
  if command == "chain" {
    let actor = argv[1] as Int
    let key = argv[2]
    let first_value = argv[3]
    let second_value = argv[4]
    let timestamp = argv[5] as Int
    let first = change.encode_first(actor, key, first_value, timestamp)?
    let second = change.encode_overwrite(first, actor, second_value, timestamp)?
    print first.hex()
    print second.hex()
  } else {
    fail "usage: encode_probe.xsh chain ACTOR KEY FIRST SECOND TIMESTAMP"
  }
}
