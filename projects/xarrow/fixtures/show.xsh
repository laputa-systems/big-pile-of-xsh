##! Print or rewrite decoded streams and files for the PyArrow comparison.
## fixtures/interop.py prints the same text from its own reading of the same bytes.
use fixtures.text
use src.compute
use src.file
use src.ipc
use src.types

pure described(data: Bytes) -> Result[Str, Error] {
  text.describe(text.read(data)?)
}

## Print the values of each input, one stream or file in base64 on each line, or its error.
cli main values(input: Path) [fs, error] {
  for line in input.read_text()?.trim().split("\n") {
    match described(line.base64_decode()?) {
      Ok(shown) => print f"ok\t{shown}"
      Err(problem) => print f"err\t{problem.message}"
    }
  }
}

pure computed(data: Bytes, indices: Str, mask: Str) -> Result[Str, Error] {
  let decoded = text.read(data)?
  let batch = decoded.batches[0]
  let positions: List[Int?] = [
    if word == "n" { null } else { word as Int }
    for word in indices.split(" ")
    if word != ""
  ]
  let flags: List[Bool?] = [
    if word == "n" { null } else { word == "1" }
    for word in mask.split(" ")
    if word != ""
  ]
  let extremes: List[Str] = collect {
    for i in range(batch.columns.len()) {
      if let Ok(col) = compute.min_max(batch.columns[i]) {
        let one = types.RecordBatch(fields: [batch.fields[i]], columns: [col], length: 2)
        yield text.describe(ipc.DecodedStream(fields: one.fields, batches: [one]))?
      } else {
        yield "-"
      }
    }
  }
  let batches = [compute.take_batch(batch, positions)?, compute.filter_batch(batch, flags)?]
  Ok(f"{text.describe(ipc.DecodedStream(fields: decoded.fields, batches:))?}\t{extremes.join(" ")}")
}

## For each line, a stream in base64, positions and a mask: print what take, filter and
## min_max give for its first batch.
cli main compute(input: Path) [fs, error] {
  for line in input.read_text()?.split("\n") {
    continue when line == ""
    let parts = line.split("\t")
    print computed(parts[0].base64_decode()?, parts[1], parts[2])?
  }
}

## Read a stream or file and write it as a stream, with strings for dictionary-encoded columns.
cli main rewrite(input: Path, output: Path) [fs, error] {
  let decoded = text.read(input.read_bytes()?)?
  let batches = [types.plain_batch(batch)? for batch in decoded.batches]
  output.write(ipc.write_stream([types.plain_field(field) for field in decoded.fields], batches)?)
}

## Read a stream or file and write it as a file, with strings for dictionary-encoded columns.
cli main archive(input: Path, output: Path) [fs, error] {
  let decoded = text.read(input.read_bytes()?)?
  let batches = [types.plain_batch(batch)? for batch in decoded.batches]
  output.write(file.write_file([types.plain_field(field) for field in decoded.fields], batches)?)
}
