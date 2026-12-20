tempdir scratch {
  let selection = scratch / "ids.json"
  let listing = run.text xsht test --list-json
  selection.write(listing)
  run xsht test --exact-ids-file $selection
}
