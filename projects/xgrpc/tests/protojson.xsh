##! JSON of typed messages against goldens from the pinned protoc and Go.
##! dev/oracle/json_test.go checks that the golden files are current and runs
##! the larger comparison, and dev/oracle/suite_test.go upstream's cases.

use xgrpc.message
use xgrpc.protojson
use xgrpc.schema
use xgrpc.typed

const KNOWN = "xgrpc.lanejson.Known"

proc lane(dir: Path) -> Result[schema.Pool] {
  Ok(schema.load((dir / p"fixtures/json/lanejson.binpb").read_bytes()?)?)
}

test written_like_go { |ctx|
  let pool = lane(ctx.core_dir)?
  var written = 0
  var refused = 0
  for line in (ctx.core_dir / p"fixtures/json/written.txt").lines()? {
    let split = line.find(" ") ?? 0
    let item = typed.decode(pool, KNOWN, line.byte_slice(0, split).base64_decode()?)?
    let want = line.byte_slice(split + 1)
    if let Ok(text) = protojson.encode(pool, item) {
      assert text == want
      written += 1
    } else {
      assert want == "error"
      refused += 1
    }
  }

  assert written == 31
  assert refused == 15
}

# One level is a message, a map entry or a message packed in an Any.
test writing_is_bounded { |ctx|
  let pool = lane(ctx.core_dir)?
  let start = typed.with_field(pool, typed.empty(pool, KNOWN)?, "small_number", .Scalar(.Number(1)))?
  var item = start
  for _ in range(4) {
    let children = typed.dict([typed.Pair(.Flag(true), .Node(item))])
    item = typed.with_field(pool, start, "children", children)?
  }

  let limits = typed.Limits(max_bytes: 200, max_depth: 8)
  assert protojson.encode(pool, item, limits:)?.byte_len() == 169
  assert protojson.encode(pool, item, limits: {...limits, max_depth: 7}) is Err(protojson.JsonError.TooDeep {limit: 7})
  assert protojson.encode(pool, item, limits: {...limits, max_bytes: 168}) is Err(protojson.JsonError.TooLarge {..})
}

test unknown_fields_are_left_out { |ctx|
  let pool = lane(ctx.core_dir)?
  let item = typed.decode(pool, KNOWN, b"\x08\x01\xa8\x1f\x01")?
  assert item.unknown.len() == 1
  assert protojson.encode(pool, item)? == "{\"smallNumber\":1}"
}

test json_names {
  let names = ["a", "_field_name3", "field__name4_", "field_0_name6", "FIELD_name12", "Field_name18__"]
  assert [schema.lower_camel(name) for name in names] == [
    "a",
    "FieldName3",
    "fieldName4",
    "field0Name6",
    "FIELDName12",
    "FieldName18",
  ]
}
