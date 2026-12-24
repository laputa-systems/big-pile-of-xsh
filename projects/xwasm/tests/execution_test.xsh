use decode
use encode
use interp
use report
use validate

# Inclusive opcode ranges. Every one-byte opcode of the 1.0 core plus the five
# sign extensions, 177 in all, and the prefix 0xfc.
const ASSIGNED = [[0, 5], [11, 17], [26, 27], [32, 36], [40, 196], [252, 252]]

# Goldens are WABT output, regenerated and compared by reference/execution.sh.
proc matches(root: Path, name: Str, count: Int) [fs, error] {
  let expected = (root / p"fixtures" / f"{name}.expected").read_lines()?
  assert expected.len() == count
  if let Ok(m) = decode.decode((root / p"fixtures" / f"{name}.wasm").read_bytes()?) {
    if let Ok(started) = interp.instantiate(m) {
      var instance = started
      var n = 0
      for item in m.exports {
        continue unless item.kind == .Func

        let result = interp.invoke(instance, item.index, [], 1000000)
        instance = interp.after(instance, result)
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

test blocks_with_several_values_match_wabt { |ctx| matches(ctx.core_dir, "blocks", 14) }

test bulk_operations_match_wabt { |ctx| matches(ctx.core_dir, "bulk", 61) }

test float_operations_match_wabt { |ctx| matches(ctx.core_dir, "float", 2884) }

test calls_loops_and_traps_match_wabt { |ctx| matches(ctx.core_dir, "calls", 30) }

test numeric_operations_match_wabt { |ctx| matches(ctx.core_dir, "numeric", 842) }

test memory_operations_match_wabt { |ctx| matches(ctx.core_dir, "memory", 359) }

test globals_tables_segments_and_start_match_wabt { |ctx| matches(ctx.core_dir, "state", 35) }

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
  interp.Instance(module: m, memory: interp.empty_memory(1))
}

test wabt_modules_encode_back_to_the_same_bytes { |ctx|
  for name in ["calls", "numeric", "memory", "state", "bulk", "blocks", "float"] {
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

test bulk_instructions_spend_fuel_by_size {
  # One unit for each instruction, and one for every eight bytes or table slot.
  for item in [
    {ins: decode.MemoryFill, cost: 125},
    {ins: decode.MemoryCopy, cost: 125},
    {ins: decode.TableCopy(0, 0), cost: 1000},
  ] {
    let instance = {
      ...with_body(
        [
          {
            flags: 0,
            min: 1,
            max: -1,
          },
        ],
        [
          {
            params: [],
            results: [],
          },
        ],
        [
          [
            .I32Const(0),
            .I32Const(1),
            .I32Const(1000),
            item.ins,
            .End,
          ],
        ],
      ),
      tables: [
        interp.Table(2000, {}),
      ],
    }
    assert interp.call(instance, "f", [], 5 + item.cost).trap == null
    assert interp.call(instance, "f", [], 4 + item.cost).trap == interp.FuelExhausted
    assert interp.call(instance, "f", [], 3 + item.cost).trap == interp.FuelExhausted
  }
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
        assert e == .Trapped(.MemoryTooLarge)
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
    if ! in_ranges(op, ASSIGNED) {
      assert decode.decode(module) == Err(decode.BadOpcode(op)), f"{op}"
    } else {
      if let Ok(m) = decode.decode(module) {
        let steps: List[decode.Instr] = [.I32Const(0), .I32Const(0), m.bodies[0].instrs[0], .End]
        let instance = {
          ...with_body([], [{params: [], results: []}], [steps]),
          globals: [interp.I32(0)],
          tables: [interp.Table(1, {})],
        }
        # The body is not validated: `call 0` recurses until the fuel is spent, and
        # there is no local 0. Any other surprise would show as another trap.
        let trap = interp.call(instance, "f", [], 10).trap
        let expected = [
          interp.Unreachable,
          interp.IntegerDivideByZero,
          interp.UninitializedElement,
          interp.FuelExhausted,
          interp.BadLocalIndex(0),
        ]
        assert trap == null or trap in expected, f"{op}"
        supported += 1
      } else {
        test.fail(f"opcode {op} did not decode")
      }
    }
  }

  assert supported == 178
}

test memory_size_and_grow_name_only_memory_zero {
  for op in [63, 64] {
    let start = b"\0asm\x01\0\0\0\x01\x04\x01`\0\0\x03\x02\x01\0\n\x06\x01\x04\0"
    assert decode.decode(bytes.concat([start, bytes.from_ints([op, 0, 11])?])) is Ok(_)
    assert decode.decode(bytes.concat([start, bytes.from_ints([op, 1, 11])?])) == Err(decode.BadMemoryIndex(1))
  }
}

test a_trap_while_starting_is_reported {
  let empty = with_body([{flags: 0, min: 1, max: -1}], [{params: [], results: []}], [[.Unreachable, .End]]).module
  assert interp.instantiate({...empty, start: 0}) is Err(.Trapped(.Unreachable))
  assert interp.instantiate({...empty, start: 0}, 0) is Err(.Trapped(.FuelExhausted))
  for offset in [65535, 65536, -1] {
    let data = [decode.Data(0, [.I32Const(offset)], b"a", .Active)]
    let started = interp.instantiate({...empty, data: data})
    if offset == 65535 { assert started is Ok(_) } else { assert started is Err(.Trapped(.OutOfBoundsMemoryAccess)) }
  }

  let tables = [decode.TableDef(flags: 0, min: 1, max: -1)]
  for offset in [0, 1, -1] {
    let elements = [decode.Element(table: 0, offset: [.I32Const(offset)], funcs: [0], mode: .Active)]
    let started = interp.instantiate({...empty, tables: tables, elements: elements})
    if offset == 0 { assert started is Ok(_) } else { assert started is Err(.Trapped(.OutOfBoundsTableAccess)) }
  }
}

test memory_growth_stops_at_the_page_cap {
  # The module declares no maximum, so only the 1024-page cap applies.
  let instance = with_body(
    [{flags: 0, min: 1, max: -1}],
    [{params: [.I32], results: [.I32]}],
    [[.LocalGet(0), .MemoryGrow, .End]],
  )
  assert interp.call(instance, "f", [.I32(1023)], 10).values == [interp.I32(1)]
  assert interp.call(instance, "f", [.I32(1023)], 10).memory.size == 67108864
  assert interp.call(instance, "f", [.I32(1024)], 10).values == [interp.I32(-1)]
}
