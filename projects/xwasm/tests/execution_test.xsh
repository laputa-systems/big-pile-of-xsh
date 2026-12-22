use decode
use encode
use interp
use report
use validate

# Inclusive opcode ranges. Every one-byte opcode of the 1.0 core plus the five
# sign extensions, 177 in all.
const ASSIGNED = [[0, 5], [11, 17], [26, 27], [32, 36], [40, 196]]
# The decoder rejects these 36: br_table, call_indirect, the float comparisons,
# clz, ctz, popcnt, rotl, rotr, and the float operations without a variant.
const UNDECODED = [
  [14, 14],
  [17, 17],
  [91, 105],
  [119, 123],
  [137, 138],
  [141, 145],
  [152, 152],
  [155, 159],
  [166, 166],
]
# These 37 decode and then trap as unsupported: globals, memory.grow, float
# arithmetic, and conversions between integers and floats or between floats.
const NOT_EXECUTED = [
  [35, 36],
  [64, 64],
  [139, 140],
  [146, 151],
  [153, 154],
  [160, 165],
  [168, 171],
  [174, 187],
]

# Goldens are WABT output, regenerated and compared by reference/execution.sh.
proc matches(root: Path, name: Str, count: Int) [fs, error] {
  let expected = (root / p"fixtures" / f"{name}.expected").read_lines()?
  assert expected.len() == count
  if let Ok(m) = decode.decode((root / p"fixtures" / f"{name}.wasm").read_bytes()?) {
    if let Ok(started) = interp.instantiate(m) {
      var instance = started
      var n = 0
      for item in m.exports {
        let result = interp.invoke(instance, item.index, [], 1000000)
        instance = {...instance, memory: result.memory}
        assert report.line(item.name, result) == expected[n]
        n += 1
      }

      assert n == count
    } else {
      test.fail(f"{name} did not instantiate")
    }
  } else {
    test.fail(f"{name} did not decode")
  }
}

test calls_loops_and_traps_match_wabt { |ctx| matches(ctx.core_dir, "calls", 30) }

test numeric_operations_match_wabt { |ctx| matches(ctx.core_dir, "numeric", 720) }

test memory_operations_match_wabt { |ctx| matches(ctx.core_dir, "memory", 359) }

pure with_body(
  memories: List[decode.Memory],
  types: List[decode.FuncType],
  bodies: List[List[decode.Instr]],
) -> interp.Instance {
  let m = decode.WasmModule(
    types:,
    func_types: range(types.len()).collect(),
    memories:,
    exports: [{name: "f", kind: .Func, index: 0}],
    bodies: [
      decode.FuncBody(locals: [], instrs: code)
      for code in bodies
    ],
  )
  {module: m, memory: interp.empty_memory(1)}
}

test wabt_modules_encode_back_to_the_same_bytes { |ctx|
  for name in ["calls", "numeric", "memory"] {
    let raw = (ctx.core_dir / p"fixtures" / f"{name}.wasm").read_bytes()?
    if let Ok(m) = decode.decode(raw) {
      if let Ok(copy) = encode.encode(m) { assert copy == raw, name } else { test.fail(f"{name} did not encode") }
    } else {
      test.fail(f"{name} did not decode")
    }
  }
}

test fuel_is_shared_with_callees {
  # Function 0 calls function 1 twice; function 1 spends three instructions.
  let instance = with_body(
    [],
    [{params: [], results: []}, {params: [], results: []}],
    [[.Call(1), .Call(1), .End], [.Nop, .Nop, .End]],
  )
  let done = interp.call(instance, "f", [], 9)
  assert done.trap == null
  assert done.fuel == 0
  assert interp.call(instance, "f", [], 8).trap == interp.FuelExhausted
}

test call_depth_stops_at_sixty_four_callers {
  # Function 0 calls itself while its argument is nonzero.
  let instance = with_body(
    [],
    [{params: [.I32], results: []}],
    [[.LocalGet(0), .If(.Empty), .LocalGet(0), .I32Const(1), .I32Sub, .Call(0), .End, .End]],
  )
  assert interp.call(instance, "f", [.I32(64)], 10000).trap == null
  assert interp.call(instance, "f", [.I32(65)], 10000).trap == interp.StackOverflow
}

test page_cap_is_1024 {
  for pages in [1024, 1025] {
    let m = decode.WasmModule(
      types: [],
      func_types: [],
      memories: [{flags: 0, min: pages, max: 0}],
      exports: [],
      bodies: [],
    )
    match interp.instantiate(m) {
      Ok(instance) => {
        assert pages == 1024
        assert instance.memory.size == 67108864
        assert instance.memory.chunks.is_empty()
      }
      Err(e) => {
        assert pages == 1025
        assert e == .BadMemoryLimit
      }
    }
  }
}

test instance_memory_is_not_changed_by_a_call {
  let instance = with_body(
    [],
    [{params: [], results: []}],
    [[.I32Const(0), .I32Const(9), .I32Store({align: 2, offset: 0}), .End]],
  )
  let result = interp.call(instance, "f", [], 100)
  assert result.memory.chunks.len() == 1
  assert instance.memory.chunks.is_empty()
}

pure in_ranges(op: Int, ranges: List[List[Int]]) -> Bool {
  range(ranges.len()) |> any { |i| ranges[i][0] <= op and op <= ranges[i][1] }
}

test opcode_inventory_is_complete {
  # One function of type [] -> [] whose body is an opcode, ten immediates and end.
  let header = b"\0asm\x01\0\0\0\x01\x04\x01`\0\0\x03\x02\x01\0\n\x0f\x01\r\0"
  var supported = 0
  for op in range(256) {
    # Block types need 0x40 as the immediate; every other immediate may be zero.
    let immediate = if op in [2, 3, 4] { 64 } else { 0 }
    let code = [op, immediate, 0, 0, 0, 0, 0, 0, 0, 0, 0, 11]
    let module = bytes.concat([header, bytes.from_ints(code)?])
    if ! in_ranges(op, ASSIGNED) or in_ranges(op, UNDECODED) {
      assert decode.decode(module) == Err(decode.BadOpcode(op)), f"{op}"
    } else {
      if let Ok(m) = decode.decode(module) {
        let instance = with_body([], [{params: [], results: []}], [[m.bodies[0].instrs[0], decode.End]])
        let trap = interp.call(instance, "f", [], 10).trap
        let unsupported = trap == interp.Unsupported(op)
        assert unsupported == in_ranges(op, NOT_EXECUTED), f"{op}"
        supported += 1 unless unsupported
      } else {
        test.fail(f"opcode {op} did not decode")
      }
    }
  }

  assert supported == 104
}

test memory_size_and_grow_name_only_memory_zero {
  for op in [63, 64] {
    let start = b"\0asm\x01\0\0\0\x01\x04\x01`\0\0\x03\x02\x01\0\n\x06\x01\x04\0"
    assert decode.decode(bytes.concat([start, bytes.from_ints([op, 0, 11])?])) is Ok(_)
    assert decode.decode(bytes.concat([start, bytes.from_ints([op, 1, 11])?])) == Err(decode.BadMemoryIndex(1))
  }
}
