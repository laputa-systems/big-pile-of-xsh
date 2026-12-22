##! Typed messages against goldens from the pinned protoc and Go, plus the
##! setter, limits and rejected descriptor sets. dev/oracle/typed_test.go
##! checks that the golden files are current and runs the larger comparison.

use bytes
use xgrpc.message
use xgrpc.schema
use xgrpc.show
use xgrpc.typed
use xgrpc.wire

const POINT = "xgrpc.lane2.Point"
const PRESENCE = "xgrpc.lane3.Presence"
const SHAPE = "xgrpc.lane2.Shape"

proc lane(dir: Path) -> Result[schema.Pool] {
  Ok(schema.load((dir / p"fixtures/typed/lane.binpb").read_bytes()?)?)
}

pure raw(items: List[Int]) -> Bytes {
  bytes.from_ints(items)?
}

pure sub(number: Int, parts: List[Bytes]) -> Bytes {
  wire.encode_length_delimited(number, bytes.concat(parts))?
}

pure named(name: Str) -> Bytes {
  sub(1, [bytes.from_text(name)])
}

pure integer(number: Int, value: Int) -> Bytes {
  wire.encode_int32_field(number, value)?
}

# A set with one proto2 file `f` that holds `parts`.
pure file_set(parts: List[Bytes]) -> Bytes {
  sub(1, [named("f"), @parts])
}

pure field(name: Str, number: Int, label: Int, type_number: Int, parts: List[Bytes]) -> Bytes {
  sub(2, [named(name), integer(3, number), integer(4, label), integer(5, type_number), @parts])
}

pure point(pool: schema.Pool, x: Int, y: Int) -> Result[typed.Message, typed.TypedError] {
  let start = typed.with_field(pool, typed.empty(pool, POINT)?, "x", .Scalar(.Number(x)))?
  typed.with_field(pool, start, "y", .Scalar(.Number(y)))
}

test goldens_from_go { |ctx|
  let pool = lane(ctx.core_dir)?
  var accepted = 0
  var rejected = 0
  for line in (ctx.core_dir / p"fixtures/typed/goldens.txt").lines()? {
    let row = line.split(" ")
    let result = typed.decode(pool, row[0], row[1].base64_decode()?)
    if row[2] == "error" {
      assert result is Err(_)
      rejected += 1
    } else {
      let item = result?
      assert show.text(item) == row[2]
      let again = typed.decode(pool, row[0], typed.encode(pool, item)?)?
      assert show.text(again) == row[2]
      accepted += 1
    }
  }

  assert accepted == 75
  assert rejected == 5
}

test services_and_streaming_flags { |ctx|
  let service = lane(ctx.core_dir)?.services["xgrpc.lane3.Shapes"]
  let shown = [f"{m.name} {m.input} {m.output} {m.client_streaming} {m.server_streaming}" for m in service.methods]
  assert shown == [
    "Get xgrpc.lane3.Presence xgrpc.lane2.Shape false false",
    "Watch xgrpc.lane3.Presence xgrpc.lane2.Shape false true",
    "Upload xgrpc.lane2.Shape xgrpc.lane3.Presence true false",
    "Talk xgrpc.lane3.Presence xgrpc.lane3.Presence true true",
  ]
}

# Go keeps such a number in the field. Python makes it an unknown field, except
# in maps. There this follows C++, see Proto2UnknownEnumThrowsAwayUnknownData
# in map_test.inc of the pinned protobuf commit, whose entry also loses field 3.
test closed_enum_numbers_become_unknown { |ctx|
  let pool = lane(ctx.core_dir)?
  # colors = [GREEN, 99, RED], palette = {"a": 99} with an extra field 3
  let data = raw([10, 1, 97, 34, 3, 1, 99, 0, 42, 7, 10, 1, 97, 16, 99, 24, 120])
  let item = typed.decode(pool, SHAPE, data)?
  assert show.text(item) == "{1=s61;4=[e1,e0];?20632a050a01611063}"
  let color: typed.Value = .Items([.Scalar(.EnumValue(99))])
  assert typed.with_field(pool, item, "colors", color) is Err(typed.TypedError.OutOfRange {..})
}

# The same class outside a map, from a proto2 enum E with the values 0 and 1.
# typed_test.go compares it with Python as "closed enum number".
test singular_closed_enum_numbers_become_unknown {
  let values = [sub(2, [named("NIL"), integer(2, 0)]), sub(2, [named("ONE"), integer(2, 1)])]
  let members = [field("e", 1, 1, 14, [sub(6, [b".E"])]), field("list", 2, 3, 14, [sub(6, [b".E"])])]
  let pool = schema.load(file_set([sub(5, [named("E"), @values]), sub(4, [named("M"), @members])]))?
  let shown = [
    show.text(typed.decode(pool, "M", raw(data))?)
    for data in [[8, 1], [8, 99], [8, 1, 8, 99], [8, 99, 8, 1], [16, 1, 16, 99, 16, 0]]
  ]
  assert shown == ["{1=e1;}", "{?0863}", "{1=e1;?0863}", "{1=e1;?0863}", "{2=[e1,e0];?1063}"]
  let item = typed.decode(pool, "M", raw([8, 99, 8, 1]))?
  assert typed.encode(pool, item)? == raw([8, 1, 8, 99])
}

test setter_clears_the_oneof_and_zero_values { |ctx|
  let pool = lane(ctx.core_dir)?
  var item = typed.empty(pool, PRESENCE)?
  item = typed.with_field(pool, item, "choice_int", .Scalar(.Number(0)))?
  assert show.text(item) == "{12=0;}"
  item = typed.with_field(pool, item, "choice_child", .Node(typed.empty(pool, PRESENCE)?))?
  assert show.text(item) == "{13={};}"
  assert typed.get(pool, item, "choice_int")? == null
  item = typed.with_field(pool, item, "implicit_int", .Scalar(.Number(4)))?
  item = typed.with_field(pool, item, "implicit_int", .Scalar(.Number(0)))?
  item = typed.with_field(pool, item, "explicit_int", .Scalar(.Number(0)))?
  item = typed.with_field(pool, item, "packed", .Items([]))?
  assert show.text(item) == "{2=0;13={};}"
  assert typed.encode(pool, item)? == raw([16, 0, 106, 0])
}

test setter_rejects_wrong_values { |ctx|
  let pool = lane(ctx.core_dir)?
  let item = typed.empty(pool, PRESENCE)?
  let number: typed.Value = .Scalar(.Number(2147483648))
  assert typed.with_field(pool, item, "implicit_int", number) is Err(typed.TypedError.OutOfRange {..})
  assert typed.with_field(pool, item, "implicit_text", number) is Err(typed.TypedError.TypeMismatch {..})
  assert typed.with_field(pool, item, "implicit_int", .Items([number])) is Err(typed.TypedError.TypeMismatch {..})
  assert typed.with_field(pool, item, "packed", .Scalar(.Unsigned(0, 1))) is Err(typed.TypedError.TypeMismatch {..})
  assert typed.with_field(pool, item, "child", .Node(point(pool, 1, 2)?)) is Err(typed.TypedError.TypeMismatch {..})
  assert typed.with_field(pool, item, "absent", number) is Err(typed.TypedError.UnknownField {..})
  assert typed.empty(pool, "xgrpc.lane3.Absent") is Err(typed.TypedError.UnknownType {..})
}

test hand_built_messages_are_checked { |ctx|
  let pool = lane(ctx.core_dir)?
  let two = typed.Message(PRESENCE, {[12]: .Scalar(.Number(1)), [14]: .Scalar(.EnumValue(1))}, [])
  assert typed.encode(pool, two) is Err(typed.TypedError.TypeMismatch {..})
  let foreign = typed.Message(PRESENCE, {[900]: .Scalar(.Number(1))}, [])
  assert typed.encode(pool, foreign) is Err(typed.TypedError.UnknownField {..})
  let misplaced = typed.Message(PRESENCE, {[1]: .Node(point(pool, 1, 2)?)}, [])
  assert typed.encode(pool, misplaced) is Err(typed.TypedError.TypeMismatch {..})
  let zero = typed.Message(PRESENCE, {[1]: .Scalar(.Number(0))}, [])
  assert typed.encode(pool, zero)? == b""
}

# An unsigned key has two forms. The setter keeps the decoded one, and an entry
# in the other form, which could repeat a key on the wire, is refused.
test unsigned_values_have_one_form {
  let entry = sub(3, [named("P"), field("key", 1, 1, 13, []), field("value", 2, 1, 4, []), sub(7, [integer(7, 1)])])
  let fields = [field("m", 1, 3, 11, [sub(6, [b".M.P"])]), field("e", 2, 1, 14, [sub(6, [b".E"])])]
  let zero = sub(5, [named("E"), sub(2, [named("NIL"), integer(2, 0)])])
  let pool = schema.load(file_set([zero, sub(4, [named("M"), entry, @fields])]))?
  let item = typed.empty(pool, "M")?
  let one = typed.Pair(.Number(1), .Scalar(.Number(4294967301)))
  let start = typed.with_field(pool, item, "m", typed.dict([one]))?
  let set = typed.with_field(pool, start, "e", .Scalar(.Number(0)))?
  assert show.text(set) == "{1=<u0000000000000001:u0000000100000005>;2=e0;}"
  assert typed.decode(pool, "M", typed.encode(pool, set)?)? == set
  let other = typed.Pair(.Unsigned(0, 1), .Scalar(.Unsigned(0, 6)))
  assert typed.with_field(pool, item, "m", typed.dict([one, other])) is Err(typed.TypedError.TypeMismatch {..})
  assert typed.with_field(pool, item, "m", typed.dict([{...one, key: .Number(-1)}])) is Err(typed.TypedError.OutOfRange {..})
  let built = typed.Message("M", {[1]: typed.dict([one])}, [])
  assert typed.encode(pool, built) is Err(typed.TypedError.TypeMismatch {..})
}

test map_entries_count_as_a_level { |ctx|
  let pool = lane(ctx.core_dir)?
  let shape = typed.with_field(pool, typed.empty(pool, SHAPE)?, "name", .Scalar(.Text("a")))?
  let entry = typed.Pair(.Text("k"), .Scalar(.EnumValue(1)))
  let item = typed.with_field(pool, shape, "palette", typed.dict([entry]))?
  let flat = {...typed.DEFAULT_LIMITS, max_depth: 0}
  let data = typed.encode(pool, item, limits: {...flat, max_depth: 1})?
  assert typed.decode(pool, SHAPE, data, limits: {...flat, max_depth: 1})? == item
  assert typed.decode(pool, SHAPE, data, limits: flat) is Err(typed.TypedError.TooDeep {..})
  assert typed.encode(pool, item, limits: flat) is Err(typed.TypedError.TooDeep {..})
  assert typed.encode(pool, shape, limits: flat) is Ok(_)
}

# Occurrences are read together, but each must be valid by itself, also one
# that a later oneof member replaces.
test repeated_occurrences_are_checked_singly { |ctx|
  let pool = lane(ctx.core_dir)?
  assert typed.decode(pool, PRESENCE, raw([90, 1, 8, 90, 1, 1])) is Err(_)
  assert typed.decode(pool, PRESENCE, raw([106, 1, 8, 96, 1])) is Err(_)
  let item = typed.decode(pool, PRESENCE, raw([106, 2, 8, 1, 96, 1, 106, 2, 16, 2, 106, 2, 24, 3]))?
  assert show.text(item) == "{13={2=2;?1803};}"
}

test required_fields_are_checked_both_ways { |ctx|
  let pool = lane(ctx.core_dir)?
  let start = typed.empty(pool, SHAPE)?
  assert typed.encode(pool, start) is Err(typed.TypedError.MissingRequired {..})
  let shape = typed.with_field(pool, start, "name", .Scalar(.Text("a")))?
  let half = typed.with_field(pool, typed.empty(pool, POINT)?, "x", .Scalar(.Number(1)))?
  let bad = typed.with_field(pool, shape, "points", .Items([.Node(half)]))?
  assert typed.encode(pool, bad) is Err(typed.TypedError.MissingRequired {..})
  let good = typed.with_field(
    pool,
    shape,
    "anchors",
    typed.dict(
      [
        typed.Pair(.Number(-1), .Node(point(pool, 1, 2)?)),
        typed.Pair(.Number(-1), .Node(point(pool, 3, 4)?)),
      ],
    ),
  )?
  assert show.text(good) == "{1=s61;6=<-1:{1=3;2=4;}>;}"
  assert show.text(typed.decode(pool, SHAPE, typed.encode(pool, good)?)?) == show.text(good)
}

test merge_into_an_existing_message { |ctx|
  let pool = lane(ctx.core_dir)?
  let start = typed.decode(pool, PRESENCE, raw([8, 1, 90, 2, 8, 2, 122, 1, 7]))?
  let merged = typed.merge(pool, start, raw([90, 2, 16, 3, 120, 8, 200, 1, 9]))?
  assert show.text(merged) == "{1=1;11={1=2;2=3;};15=[u0000000000000007,u0000000000000008];?c80109}"
}

test limits { |ctx|
  let pool = lane(ctx.core_dir)?
  let small = typed.Limits(max_bytes: 3, max_depth: 1)
  assert typed.decode(pool, PRESENCE, raw([8, 1, 16, 1]), limits: small) is Err(typed.TypedError.TooLarge {..})
  assert typed.decode(pool, PRESENCE, raw([90, 0]), limits: small) is Ok(_)
  assert typed.decode(pool, PRESENCE, raw([90, 2, 90, 0]), limits: {...small, max_bytes: 9}) is Err(typed.TypedError.TooDeep {..})
  let item = typed.decode(pool, PRESENCE, raw([90, 2, 90, 0]))?
  assert typed.encode(pool, item, limits: {...small, max_bytes: 9}) is Err(typed.TypedError.TooDeep {..})
  assert typed.encode(pool, item, limits: {...small, max_depth: 9}) is Err(typed.TypedError.TooLarge {..})
}

test every_truncation_is_an_error_or_a_message { |ctx|
  let pool = lane(ctx.core_dir)?
  let data = raw([8, 1, 90, 5, 34, 3, 97, 98, 99, 122, 2, 1, 2, 57, 1])
  let valid = [n for n in range(data.len() + 1) if typed.decode(pool, PRESENCE, data.slice(0, n)) is Ok(_)]
  assert valid == [0, 2, 9, 13]
}

test rejected_descriptor_sets {
  assert schema.load(bytes.zero(schema.MAX_SET_BYTES + 1)?) is Err(schema.SchemaError.TooLarge {..})
  assert schema.load(raw([10])) is Err(schema.SchemaError.Malformed {..})
  let editions = sub(12, [b"editions"])
  assert schema.load(file_set([editions, integer(14, 1000)])) is Ok(_)
  # Editions 2024 and 2026, no edition number, a number without the syntax, and another syntax.
  for parts in [
    [editions, integer(14, 1001)],
    [editions, integer(14, 1002)],
    [editions],
    [integer(14, 1000)],
    [sub(12, [b"proto4"])],
  ] {
    assert schema.load(file_set(parts)) is Err(schema.SchemaError.Unsupported {..})
  }

  # Features without an edition, an unknown value, and required fields as the default.
  assert schema.load(file_set([sub(8, [sub(50, [integer(2, 2)])])])) is Err(schema.SchemaError.Invalid {..})
  for feature in [integer(1, 4), integer(2, 0), integer(3, 3), integer(5, 3), integer(1, 3)] {
    let options = sub(8, [sub(50, [feature])])
    assert schema.load(file_set([editions, integer(14, 1000), options])) is Err(schema.SchemaError.Invalid {..})
  }

  let bad_fields = [
    # Number zero, a reserved number, label four, type nineteen.
    [field("a", 0, 1, 5, [])],
    [field("a", 19000, 1, 5, [])],
    [field("a", 1, 4, 5, [])],
    [field("a", 1, 1, 19, [])],
    # A relative type name, a missing message and a missing enum.
    [field("a", 1, 1, 11, [sub(6, [b"M"])])],
    [field("a", 1, 1, 11, [sub(6, [b".N"])])],
    [field("a", 1, 1, 14, [sub(6, [b".M"])])],
    # The same number and the same name twice.
    [field("a", 1, 1, 5, []), field("b", 1, 1, 5, [])],
    [field("a", 1, 1, 5, []), field("a", 2, 1, 5, [])],
    # A oneof index without a oneof, and packed text.
    [field("a", 1, 1, 5, [integer(9, 0)])],
    [field("a", 1, 3, 9, [sub(8, [integer(2, 1)])])],
  ]
  for fields in bad_fields {
    assert schema.load(file_set([sub(4, [named("M"), @fields])])) is Err(schema.SchemaError.Invalid {..})
  }

  # A map whose enum has no zero, which stands for an absent value.
  let one = sub(5, [named("E"), sub(2, [named("ONE"), integer(2, 1)])])
  let entry = sub(
    3,
    [named("P"), field("key", 1, 1, 5, []), field("value", 2, 1, 14, [sub(6, [b".E"])]), sub(7, [integer(7, 1)])],
  )
  let map_message = sub(4, [named("M"), entry, field("m", 1, 3, 11, [sub(6, [b".M.P"])])])
  assert schema.load(file_set([one, map_message])) is Err(schema.SchemaError.Invalid {..})
  let zero = sub(5, [named("E"), sub(2, [named("NIL"), integer(2, 0)])])
  assert schema.load(file_set([zero, map_message])) is Ok(_)
  let twice = file_set([sub(4, [named("M")]), sub(4, [named("M")])])
  assert schema.load(twice) is Err(schema.SchemaError.Invalid {..})
  let rpc = sub(2, [named("Call"), sub(2, [b".M"]), sub(3, [b".Absent"])])
  let service = file_set([sub(4, [named("M")]), sub(6, [named("S"), rpc])])
  assert schema.load(service) is Err(schema.SchemaError.Invalid {..})
  var deep = sub(3, [named("M")])
  for _ in range(33) { deep = sub(3, [named("M"), deep]) }
  assert schema.load(file_set([sub(4, [named("M"), deep])])) is Err(schema.SchemaError.TooLarge {..})
}

# Each of these is also refused by Go protodesc, see TestTypedRejectedSchemas.
test invalid_declarations {
  let proto3 = sub(12, [b"proto3"])
  let zero = sub(2, [named("NIL"), integer(2, 0)])
  let bad = [
    [proto3, sub(4, [named("M"), field("a", 1, 2, 5, [])])],
    [sub(4, [named("M")]), sub(5, [named("M"), zero])],
    [sub(4, [named("M")]), sub(5, [named("E"), sub(2, [named("M"), integer(2, 0)])])],
    [proto3, sub(5, [named("E"), sub(2, [named("ONE"), integer(2, 1)]), zero])],
    [sub(5, [named("E"), zero, sub(2, [named("NONE"), integer(2, 0)])])],
    [sub(4, [named("M"), sub(8, [named("o")])])],
  ]
  for parts in bad {
    assert schema.load(file_set(parts)) is Err(schema.SchemaError.Invalid {..})
  }

  let alias = [sub(5, [named("E"), zero, sub(2, [named("NONE"), integer(2, 0)]), sub(3, [integer(2, 1)])])]
  assert schema.load(file_set(alias)) is Ok(_)
}

test message_set_types_are_refused {
  let pool = schema.load(file_set([sub(4, [named("M"), sub(7, [integer(1, 1)])])]))?
  assert typed.decode(pool, "M", b"") is Err(typed.TypedError.UnsupportedType {..})
}

test binary32_fields_keep_the_rounded_value {
  let pool = schema.load(file_set([sub(4, [named("M"), field("f", 1, 1, 2, [])])]))?
  let item = typed.with_field(pool, typed.empty(pool, "M")?, "f", .Scalar(.Real(0.1)))?
  assert show.text(item) == "{1=d3fb99999a0000000;}"
  assert show.text(typed.decode(pool, "M", typed.encode(pool, item)?)?) == show.text(item)
}
