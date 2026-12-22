##! The text form of decoded values that the PyArrow comparison uses.
use src.codec as xcodec
use src.file
use src.ipc
use src.types

# One text for each value: numbers in decimal, floats as their binary64 bytes, strings and
# bytes in hexadecimal, lists in brackets and structs in braces.
pure cells(col: types.Column) -> Result[List[Str], Error] {
  match col {
    types.U64Col(values) => Ok([if v == null { "null" } else { types.uint64_text(v) } for v in values])
    types.F64Col(values) | .F32Col(values) => Ok(
      [
        if v == null { "null" } else { xcodec.pack_float64_le(v)?.hex() }
        for v in values
      ],
    )
    types.BoolCol(values) => Ok([if v == null { "null" } else { f"{v}" } for v in values])
    types.Utf8Col(values) => Ok([if v == null { "null" } else { f"s{bytes.from_text(v).hex()}" } for v in values])
    types.BinaryCol(values) => Ok([if v == null { "null" } else { f"x{v.hex()}" } for v in values])
    types.DictCol(data) => cells(.Utf8Col(types.dictionary_strings(data)?))
    types.ListCol(data) => {
      let inner = cells(data.values)?
      Ok(
        [
          if data.valid[i] { f"[{inner[data.offsets[i]..data.offsets[i + 1]].join(",")}]" } else { "null" }
          for i in range(data.valid.len())
        ],
      )
    }
    types.StructCol(data) => {
      let inner = [cells(child)? for child in data.children]
      Ok(
        [
          if data.valid[i] { f"{{{[child[i] for child in inner].join(",")}}}" } else { "null" }
          for i in range(data.valid.len())
        ],
      )
    }
    else => Ok([if v == null { "null" } else { f"{v}" } for v in types.integer_values(col) ?? []])
  }
}

## Read a stream, or a file if the data starts like one.
export pure read(data: Bytes) -> Result[ipc.DecodedStream, Error] {
  return file.read_file(data) when data.len() >= 6 and data[..6] == b"ARROW1"
  ipc.read_stream(data)
}

## The values of every column of every batch, as fixtures/interop.py prints them.
export pure describe(decoded: ipc.DecodedStream) -> Result[Str, Error] {
  let texts: List[Str] = collect {
    for batch in decoded.batches {
      for i in range(batch.columns.len()) {
        let name = bytes.from_text(batch.fields[i].name).hex()
        yield f"{name}={cells(batch.columns[i])?.join(" ")}"
      }

      yield "."
    }
  }

  Ok(texts.join(";"))
}
