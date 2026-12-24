##! Decode a message with COUNT repetitions of one shape, or read one as JSON and
##! write it, for the growth test
##! in tests/growth.xsh. Usage: growth.xsh MODE COUNT, from the lane.

use bytes
use xgrpc.protojson
use xgrpc.schema
use xgrpc.typed
use xgrpc.wire

const PRESENCE = "xgrpc.lane3.Presence"
const SHAPE = "xgrpc.lane2.Shape"

pure repeated(items: List[Int], count: Int) -> Bytes {
  let unit = bytes.from_ints(items)?
  bytes.concat([unit for _ in range(count)])
}

pure entries(count: Int) -> Bytes {
  let tail = bytes.from_ints([16, 1])?
  bytes.concat(
    [
      wire.encode_length_delimited(
        5,
        bytes.concat([wire.encode_length_delimited(1, bytes.from_text(f"{i}"))?, tail]),
      )?
      for i in range(10000, 10000 + count)
    ],
  )
}

pure payload(mode: Str, count: Int) -> Result[Bytes, Error] {
  match mode {
    "unpacked" => Ok(repeated([128, 1, 1], count))
    "packed" => Ok(wire.encode_length_delimited(15, repeated([1], count))?)
    "unknown" => Ok(repeated([248, 1, 1], count))
    # Fields 11 and 13 hold the same message type, 13 within a oneof.
    "merged" => Ok(repeated([90, 3, 128, 1, 1], count))
    "merged member" => Ok(repeated([106, 3, 128, 1, 1], count))
    "replaced member" => Ok(repeated([106, 3, 128, 1, 1, 96, 1], count))
    "messages" => Ok(repeated([18, 4, 8, 2, 16, 4], count))
    "map" => Ok(entries(count))
    # An unknown field within a group that occurs again.
    "merged group" => Ok(repeated([59, 8, 1, 248, 1, 1, 60], count))
    else => Err(error.failure(f"unknown mode {mode}"))
  }
}

pure json_text(mode: Str, count: Int) -> Result[Str, Error] {
  let items = range(count)
  match mode {
    "json numbers" => Ok(f"{{\"colors\":[{[f"{i}" for i in items].join(",")}]}}")
    "json objects" => Ok(f"{{\"values\":[{[f"{{\"a\":[{i}]}}" for i in items].join(",")}]}}")
    "json map" => Ok(f"{{\"names\":{{{[f"\"{i}\":\"x\"" for i in items].join(",")}}}}}")
    "json escapes" => Ok(f"{{\"text\":\"{"\\\"".repeat(count)?}\"}}")
    else => Err(error.failure(f"unknown mode {mode}"))
  }
}

proc main(mode: Str, count: Str) [fs, error, io] {
  if mode.starts_with("json ") {
    let pool = schema.load(p"fixtures/json/lanejson.binpb".read_bytes()?)?
    let item = protojson.decode(pool, "xgrpc.lanejson.Known", json_text(mode, count as Int)?)?
    print f"{protojson.encode(pool, item)?.byte_len()}"
    return
  }

  let pool = schema.load(p"fixtures/typed/lane.binpb".read_bytes()?)?
  let body = payload(mode, count as Int)?
  let is_shape = mode in ["messages", "map", "merged group"]
  let data = if is_shape { bytes.concat([bytes.from_ints([10, 1, 97])?, body]) } else { body }
  let item = typed.decode(pool, if is_shape { SHAPE } else { PRESENCE }, data)?
  print f"{item.fields.len()}"
}
