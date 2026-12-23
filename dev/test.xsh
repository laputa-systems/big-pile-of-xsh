# Buildlib keeps no output of a check, so CI names a directory for it in BPOX_LOGS.
const LOGGED = r"""exec xsht test --exact-ids-file "$1" > "$2/${PWD##*/}.log" 2>&1"""

tempdir scratch {
  let selection = scratch / "ids.json"
  let listing = run.text xsht test --list-json
  selection.write(listing)
  if let Ok(logs) = e"BPOX_LOGS" {
    run sh -c $LOGGED sh $selection $logs
  } else {
    run xsht test --exact-ids-file $selection
  }
}
