##! Print or rewrite decoded streams and files for the PyArrow comparison.
## fixtures/interop.py prints the same text from its own reading of the same bytes.
use fixtures.text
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
