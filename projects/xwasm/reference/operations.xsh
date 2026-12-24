##! Prints a WAT module with one parameterless export per case, for every
##! numeric and memory operation the interpreter supports. It holds operands
##! only; the expected results come from running the module in WABT.
##! Usage: xsh reference/operations.xsh numeric|memory|float

const PAIRS_32 = [
  ["0", "0"],
  ["1", "0"],
  ["7", "-3"],
  ["-7", "3"],
  ["-1", "1"],
  ["-1", "-1"],
  ["2147483647", "1"],
  ["-2147483648", "-1"],
  ["-2147483648", "1"],
  ["-2147483648", "2147483647"],
  ["0x80000000", "31"],
  ["0x12345678", "32"],
  ["0x9abcdef0", "-31"],
  ["0xffff0000", "0x0f0ff0f0"],
]
const PAIRS_64 = [
  ["0", "0"],
  ["1", "0"],
  ["7", "-3"],
  ["-7", "3"],
  ["-1", "1"],
  ["-1", "-1"],
  ["9223372036854775807", "1"],
  ["-9223372036854775808", "-1"],
  ["-9223372036854775808", "1"],
  ["-9223372036854775808", "9223372036854775807"],
  ["0x8000000000000000", "63"],
  ["0x0123456789abcdef", "64"],
  ["0xfedcba9876543210", "-31"],
  ["0xffffffff00000000", "0x0f0ff0f0f0f00f0f"],
]
# Bit patterns: zeros, the smallest and largest subnormal, one and its neighbors,
# halves, the edges of each integer type, the largest finite value, infinity, and a
# quiet and a signaling NaN. Each is also used with its sign bit set.
const SINGLES = [
  "0x00000000",
  "0x00000001",
  "0x007fffff",
  "0x00800000",
  "0x3effffff",
  "0x3f000000",
  "0x3f7fffff",
  "0x3f800000",
  "0x3fc00000",
  "0x3fffffff",
  "0x40200000",
  "0x4b000001",
  "0x4effffff",
  "0x4f000000",
  "0x4f000001",
  "0x4f7fffff",
  "0x4f800000",
  "0x5effffff",
  "0x5f000000",
  "0x5f000001",
  "0x5f7fffff",
  "0x5f800000",
  "0x7f7fffff",
  "0x7f800000",
  "0x7fc00000",
  "0x7fa00001",
]
const DOUBLES = [
  "0x0000000000000000",
  "0x0000000000000001",
  "0x000fffffffffffff",
  "0x0010000000000000",
  "0x3fdfffffffffffff",
  "0x3fe0000000000000",
  "0x3fefffffffffffff",
  "0x3ff0000000000000",
  "0x3ff8000000000000",
  "0x3fffffffffffffff",
  "0x4004000000000000",
  "0x41dfffffffc00000",
  "0x41dfffffffffffff",
  "0x41e0000000000000",
  "0x41e0000000100000",
  "0x41e0000000200000",
  "0x41efffffffe00000",
  "0x41efffffffffffff",
  "0x41f0000000000000",
  "0x4330000000000001",
  "0x43dfffffffffffff",
  "0x43e0000000000000",
  "0x43e0000000000001",
  "0x43efffffffffffff",
  "0x43f0000000000000",
  "0x7fefffffffffffff",
  "0x7ff0000000000000",
  "0x7ff8000000000000",
  "0x7ff4000000000001",
]
# Pairs for the binary operations, as positions in SINGLES or DOUBLES and a sign for each.
const PAIRS = [
  [0, 1, 0, 1],
  [0, 1, 0, -1],
  [0, -1, 0, 1],
  [7, 1, 0, 1],
  [7, 1, 0, -1],
  [0, 1, 7, -1],
  [7, 1, 7, 1],
  [7, 1, 7, -1],
  [7, 1, 1, 1],
  [7, -1, 9, 1],
  [8, 1, 10, -1],
  [6, 1, 4, 1],
  [11, 1, 8, -1],
  [1, 1, 1, 1],
  [1, 1, 5, 1],
  [2, 1, 1, 1],
  [2, -1, 9, 1],
  [3, 1, 9, 1],
  [3, 1, 10, -1],
  [1, 1, 22, 1],
  [13, 1, 12, -1],
  [15, 1, 6, 1],
  [22, 1, 22, 1],
  [22, 1, 9, 1],
  [22, -1, 5, 1],
  [7, 1, 14, 1],
  [9, 1, 11, 1],
]

# The last four patterns of each list: largest, infinity, quiet and signaling NaN.
const SPECIAL = [[-4, -3], [-3, -4], [-3, -3], [7, -3], [-3, 0], [7, -2], [-2, 7], [-1, 0], [-2, -1]]

const WORDS = [
  "0",
  "1",
  "-1",
  "0x7fffffff",
  "0x80000000",
  "0x7fffffbf",
  "0x7fffffc0",
  "0x1000001",
  "0x1000002",
  "0x1000003",
  "-0x1000001",
  "-0x1000003",
  "0xffffff7f",
  "0xffffff80",
]
const LONGS = [
  "0",
  "1",
  "-1",
  "0x1000003",
  "0x7fffffffffffffff",
  "0x8000000000000000",
  "0x20000000000001",
  "0x20000000000003",
  "-0x20000000000001",
  "-0x20000000000003",
  "0x7ffffffffffffdff",
  "0x7ffffffffffffe00",
  "0x80000000000003ff",
  "0x8000000000000400",
  "0x8000000000000401",
  "0x8000000000000c00",
  "0xfffffffffffffbff",
  "0xfffffffffffffc00",
  "0x7fffffbfffffffff",
  "0x7fffffc000000000",
  "0x4000004000000000",
  "0x4000004000000001",
  "0x8000008000000000",
  "0x8000008000000001",
  "0x7fffff4000000001",
  "-0x4000004000000001",
  "-0x4000004000000000",
  "0xffffff7fffffffff",
  "0xffffff8000000000",
]
const BINARY = "add sub mul div_s div_u rem_s rem_u and or xor shl shr_s shr_u rotl rotr eq ne lt_s lt_u gt_s gt_u le_s le_u ge_s ge_u"
const FIRST_COMPARISON = 15

proc emit(name: Str, result_type: Str, body: Str) [error, io] {
  let results = if result_type == "" { "" } else { f" (result {result_type})" }
  print f"  (func (export \"{name}\"){results} {body})"
}

proc numeric() {
  for kind in ["i32", "i64"] {
    let pairs = if kind == "i32" { PAIRS_32 } else { PAIRS_64 }
    let names = BINARY.split(" ")
    for index in range(names.len()) {
      let op = f"{kind}.{names[index]}"
      let result_type = if index >= FIRST_COMPARISON { "i32" } else { kind }
      for n in range(pairs.len()) {
        emit(f"{op}/{n}", result_type, f"({op} ({kind}.const {pairs[n][0]}) ({kind}.const {pairs[n][1]}))")
      }
    }

    for name in ["eqz", "extend8_s", "extend16_s", "clz", "ctz", "popcnt"] {
      let op = f"{kind}.{name}"
      let result_type = if op.ends_with("eqz") { "i32" } else { kind }
      for value in ["0", "1", "0x7f", "0x80", "0x7fff", "0x8000", "-1", "0x40000100", "0x80000000"] {
        emit(f"{op}/{value}", result_type, f"({op} ({kind}.const {value}))")
      }
    }
  }

  for value in ["0", "-1", "0x7fffffff", "0x80000000", "0xffffffff", "0x123456789", "-9223372036854775808"] {
    emit(f"i64.extend32_s/{value}", "i64", f"(i64.extend32_s (i64.const {value}))")
    emit(f"i32.wrap_i64/{value}", "i32", f"(i32.wrap_i64 (i64.const {value}))")
  }

  for value in ["0", "1", "0x7fffffff", "0x80000000", "-1"] {
    emit(f"i64.extend_i32_s/{value}", "i64", f"(i64.extend_i32_s (i32.const {value}))")
    emit(f"i64.extend_i32_u/{value}", "i64", f"(i64.extend_i32_u (i32.const {value}))")
  }

  # Bit patterns: -0, infinity, a quiet and a signaling NaN with payloads.
  for value in ["0x80000000", "0x7f800000", "0x7fc12345", "0xffa00001"] {
    emit(f"f32.reinterpret_i32/{value}", "i32", f"(i32.reinterpret_f32 (f32.reinterpret_i32 (i32.const {value})))")
  }

  for value in ["0x8000000000000000", "0x7ff0000000000000", "0x7ff8123456789abc", "0xfff4000000000001"] {
    emit(f"f64.reinterpret_i64/{value}", "i64", f"(i64.reinterpret_f64 (f64.reinterpret_i64 (i64.const {value})))")
  }

  emit("f32.const", "i32", "(i32.reinterpret_f32 (f32.const -nan:0x212345))")
  emit("f64.const", "i64", "(i64.reinterpret_f64 (f64.const -0x1.8p-1074))")
}

# Every pattern of a float type as an operand, with and without its sign bit.
pure operands(kind: Str) -> List[Str] {
  let single = kind == "f32"
  let convert = if single { "f32.reinterpret_i32" } else { "f64.reinterpret_i64" }
  let int = if single { "i32" } else { "i64" }
  let sign = if single { "0x80000000" } else { "0x8000000000000000" }
  collect {
    for bits in if single { SINGLES } else { DOUBLES } {
      yield f"({convert} ({int}.const {bits}))"
      yield f"({convert} ({int}.xor ({int}.const {bits}) ({int}.const {sign})))"
    }
  }
}

# A float result is shown as its bits. The specification leaves the sign and payload
# of a computed NaN open, so \$f32 and \$f64 replace every NaN by the canonical one.
proc float() {
  print "  (func \$f32 (param f32) (result i32) (select (i32.const 0x7fc00000) (i32.reinterpret_f32 (local.get 0)) (f32.ne (local.get 0) (local.get 0))))"
  print "  (func \$f64 (param f64) (result i64) (select (i64.const 0x7ff8000000000000) (i64.reinterpret_f64 (local.get 0)) (f64.ne (local.get 0) (local.get 0))))"
  for kind in ["f32", "f64"] {
    let values = operands(kind)
    let bits = if kind == "f32" { "i32" } else { "i64" }
    # The operand without its sign is at an even position, the negative one after it.
    let pairs = collect {
      for p in PAIRS { yield [p[0] * 2 + (1 - p[1]) / 2, p[2] * 2 + (1 - p[3]) / 2] }
      for p in SPECIAL { yield [(p[0] * 2 + values.len()) % values.len(), (p[1] * 2 + values.len()) % values.len()] }
    }
    for name in "add sub mul div min max copysign eq ne lt gt le ge".split(" ") {
      let op = f"{kind}.{name}"
      for n in range(pairs.len()) {
        let call = f"({op} {values[pairs[n][0]]} {values[pairs[n][1]]})"
        if name.byte_len() == 2 {
          emit(f"{op}/{n}", "i32", call)
        } else {
          emit(f"{op}/{n}", bits, f"(call \${kind} {call})")
        }
      }
    }

    for name in "abs neg ceil floor trunc nearest sqrt".split(" ") {
      let op = f"{kind}.{name}"
      for n in range(values.len()) { emit(f"{op}/{n}", bits, f"(call \${kind} ({op} {values[n]}))") }
    }

    # Only the sign bit of a NaN may change here.
    for name in ["abs", "neg"] {
      let op = f"{kind}.{name}"
      for n in range(values.len() - 4, values.len()) {
        emit(f"{op}/bits-{n}", bits, f"({bits}.reinterpret_{kind} ({op} {values[n]}))")
      }
    }

    for target in ["i32", "i64"] {
      for sign in ["s", "u"] {
        let op = f"{target}.trunc_{kind}_{sign}"
        for n in range(values.len()) { emit(f"{op}/{n}", target, f"({op} {values[n]})") }

        let integers = if target == "i32" { WORDS } else { LONGS }
        let convert = f"{kind}.convert_{target}_{sign}"
        for value in integers {
          emit(f"{convert}/{value}", bits, f"(call \${kind} ({convert} ({target}.const {value})))")
        }
      }
    }

    let resize = if kind == "f32" { "f64.promote_f32" } else { "f32.demote_f64" }
    let other = if kind == "f32" { "f64" } else { "f32" }
    let other_bits = if kind == "f32" { "i64" } else { "i32" }
    for n in range(values.len()) {
      emit(f"{resize}/{n}", other_bits, f"(call \${other} ({resize} {values[n]}))")
    }

    for target in ["i32", "i64"] {
      for sign in ["s", "u"] {
        let op = f"{target}.trunc_sat_{kind}_{sign}"
        for n in range(values.len()) { emit(f"{op}/{n}", target, f"({op} {values[n]})") }
      }
    }
  }
}

# Addresses for an access of `width` bytes in one page: inside a word, across
# words, across 512-byte chunks, the last one that fits, then ones that trap.
# An effective address is a 33-bit sum, so -4 plus 8 must trap, not wrap to 4.
pure places(width: Int) -> List[List[Str]] {
  [
    ["0", "0"],
    ["8", "1"],
    ["13", "0"],
    ["500", "11"],
    ["1021", "0"],
    ["0", f"{65536 - width}"],
    [f"{65536 - width}", "0"],
    [f"{65537 - width}", "0"],
    ["65536", "0"],
    ["0", "65536"],
    ["-4", "8"],
    ["-1", "0"],
    ["0", "4294967295"],
    ["-1", "4294967295"],
  ]
}

pure width_of(op: Str) -> Int {
  let access = op.split(".")[1]
  if "8" in access { 1 } else if "16" in access { 2 } else if "32" in access { 4 } else if "64." in op { 8 } else { 4 }
}

pure as_bits(op: Str, load: Str) -> Str {
  if op.starts_with("f32") {
    f"(i32.reinterpret_f32 {load})"
  } else if op.starts_with("f64") {
    f"(i64.reinterpret_f64 {load})"
  } else {
    load
  }
}

proc memory() {
  # A repeating pattern whose bytes all differ and half of which are negative.
  let pattern = "0xf1e2d3c4b5a69788"
  print f"  (func (export \"seed\") (local i32) (loop \$l (i64.store (local.get 0) (i64.xor (i64.const {pattern}) (i64.extend_i32_u (local.get 0)))) (br_if \$l (i32.lt_u (local.tee 0 (i32.add (local.get 0) (i32.const 8))) (i32.const 1048)))) (i64.store (i32.const 65528) (i64.const {pattern})))"
  let loads = "i32.load i32.load8_u i32.load8_s i32.load16_u i32.load16_s i64.load i64.load8_u i64.load8_s i64.load16_u i64.load16_s i64.load32_u i64.load32_s f32.load f64.load"
  for op in loads.split(" ") {
    let result_type = if "64." in op { "i64" } else { "i32" }
    let spots = width_of(op) |> places(_)
    for n in range(spots.len()) {
      emit(f"{op}/{n}", result_type, as_bits(op, f"({op} offset={spots[n][1]} (i32.const {spots[n][0]}))"))
    }
  }

  let stores = "i32.store i32.store8 i32.store16 i64.store i64.store8 i64.store16 i64.store32 f32.store f64.store"
  for op in stores.split(" ") {
    let kind = op.split(".")[0]
    let value = if kind == "f32" {
      "(f32.reinterpret_i32 (i32.const 0xffa1b2c3))"
    } else if kind == "f64" {
      "(f64.reinterpret_i64 (i64.const 0xfff4a1b2c3d4e5f6))"
    } else {
      f"({kind}.const -0x5a4b3c2e)"
    }
    let spots = width_of(op) |> places(_)
    for n in range(spots.len()) {
      emit(f"{op}/{n}", "", f"({op} offset={spots[n][1]} (i32.const {spots[n][0]}) {value})")
    }

    # Digest of every byte the stores above may have touched.
    for region in ["0", "480", "1000", "65472"] {
      emit(f"{op}/after-{region}", "i64", f"(call \$digest (i32.const {region}))")
    }
  }

  print "  (func \$digest (param i32) (result i64) (local i32 i64) (loop \$l (local.set 2 (i64.add (i64.mul (local.get 2) (i64.const 31)) (i64.load (i32.add (local.get 0) (local.get 1))))) (br_if \$l (i32.lt_u (local.tee 1 (i32.add (local.get 1) (i32.const 8))) (i32.const 64)))) (local.get 2))"
}

cli main(part: Str) [error, io] {
  print "(module"
  match part {
    "numeric" => numeric()
    "memory" => {
      print "  (memory 1)"
      memory()
    }
    "float" => float()
    else => fail "expected numeric, memory or float"
  }

  print ")"
}
