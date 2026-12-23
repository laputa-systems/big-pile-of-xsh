##! JSON of typed messages against goldens from the pinned protoc and Go.
##! dev/oracle/json_test.go checks that the golden files are current and runs
##! the larger comparison, and dev/oracle/suite_test.go upstream's cases.

use xgrpc.jsontext
use xgrpc.message
use xgrpc.protojson
use xgrpc.schema
use xgrpc.show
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

test read_like_go { |ctx|
  let pool = lane(ctx.core_dir)?
  var accepted = 0
  var refused = 0
  for line in (ctx.core_dir / p"fixtures/json/read.txt").lines()? {
    let row = line.split("\t")
    if let Ok(item) = protojson.decode(pool, KNOWN, row[0]) {
      let want = typed.decode(pool, KNOWN, row[1].base64_decode()?)?
      assert show.text(item) == show.text(want), row[0]
      assert item == want or row[0].find("NaN") != null
      let again = protojson.decode(pool, KNOWN, protojson.encode(pool, item)?)?
      assert show.text(again) == show.text(want), row[0]
      accepted += 1
    } else {
      assert row[1] == "error", row[0]
      refused += 1
    }
  }

  assert accepted == 22
  assert refused == 25
}

test unknown_names_can_be_ignored { |ctx|
  let pool = lane(ctx.core_dir)?
  let text = "{\"missing\": {\"a\": [1]}, \"color\": \"BLUE\", \"colors\": [\"COLOR_RED\", \"BLUE\"], \"smallNumber\": 1}"
  assert protojson.decode(pool, KNOWN, text) is Err(protojson.JsonError.UnknownName {name: "xgrpc.lanejson.Known.missing"})
  let item = protojson.decode(pool, KNOWN, text, ignore_unknown: true)?
  assert protojson.encode(pool, item)? == "{\"smallNumber\":1,\"colors\":[\"COLOR_RED\"]}"
  # What is ignored still has to be JSON.
  assert protojson.decode(pool, KNOWN, "{\"missing\": 01}", ignore_unknown: true) is Err(protojson.JsonError.Syntax {..})
}

# What can be read can be written on the wire, so both count the same levels.
test reading_is_bounded { |ctx|
  let pool = lane(ctx.core_dir)?
  let limits = typed.Limits(max_bytes: 200, max_depth: 8)
  let nested = "{\"children\":{\"true\":".repeat(4)? + "{}" + "}}".repeat(4)?
  let item = protojson.decode(pool, KNOWN, nested, limits:)?
  assert typed.encode(pool, item, limits:)?.len() == 24
  let lower = {...limits, max_depth: 7}
  assert protojson.decode(pool, KNOWN, nested, limits: lower) is Err(protojson.JsonError.TooDeep {limit: 7})
  assert typed.encode(pool, item, limits: lower) is Err(typed.TypedError.TooDeep {limit: 7})
  let shorter = {...limits, max_bytes: nested.byte_len() - 1}
  assert protojson.decode(pool, KNOWN, nested, limits: shorter) is Err(protojson.JsonError.TooLarge {..})
}

test json_text_errors {
  assert jsontext.parse("[1, 2") is Err(jsontext.SyntaxError.Unexpected {offset: 5})
  assert jsontext.parse("{\"a\": 1, \"\\u0061\": 2}") is Err(jsontext.SyntaxError.DuplicateName {name: "a", offset: 9})
  assert jsontext.parse("\"a\tb\"") is Err(jsontext.SyntaxError.Unexpected {offset: 0})
  assert jsontext.parse("[[]]", max_depth: 1) is Err(jsontext.SyntaxError.TooDeep)
  assert jsontext.parse("\"\\\\\"")? == .Text("\\")
  assert jsontext.parse(" [ 1.50 , true , null ] ")? == .Items([.Number("1.50"), .Flag(true), .Nothing])
}
