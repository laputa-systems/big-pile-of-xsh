##! WebAssembly binary encoder for the scoped xwasm core.
##! Re-encodes decoded modules back to binary form. Used to prove
##! decode/encode round-trip fidelity on hand-authored fixtures.

use decode
use leb

## Encoder failure kinds.
export enum EncodeError {
    BadValType,
    BadBlockType,
    BadInstr(Int),
}

pure byte_vec(vals: List[Int]) -> Result[Bytes, EncodeError] {
  if let Ok(b) = bytes.from_ints(vals) {
    Ok(b)
  } else {
    Err(BadInstr(0))
  }
}

pure leb_u(n: Int) -> Result[Bytes, EncodeError] {
  if let Ok(b) = leb.encode_u(n) {
    Ok(b)
  } else {
    Err(BadInstr(n))
  }
}

pure leb_s(n: Int) -> Result[Bytes, EncodeError] {
  if let Ok(b) = leb.encode_s(n) {
    Ok(b)
  } else {
    Err(BadInstr(n))
  }
}

pure section(id: Int, payload: Bytes) -> Result[Bytes, EncodeError] {
  if let Ok(sz) = leb_u(payload.len()) {
    if let Ok(h) = bytes.from_ints([id]) {
      Ok(bytes.concat([h, sz, payload]))
    } else {
      Err(BadInstr(id))
    }
  } else {
    Err(BadInstr(id))
  }
}

pure vec_of(parts: List[Bytes]) -> Result[Bytes, EncodeError] {
  if let Ok(count) = leb_u(parts.len()) {
    Ok(bytes.concat([count, @parts]))
  } else {
    Err(BadInstr(0))
  }
}

pure val_type_byte(v: decode.ValType) -> Result[Bytes, EncodeError] {
  match v {
    decode.I32 => byte_vec([127])?
    decode.I64 => byte_vec([126])?
    decode.F32 => byte_vec([125])?
    decode.F64 => byte_vec([124])?
  }
}

pure type_vec(vals: List[decode.ValType]) -> Result[Bytes, EncodeError] {
  var parts = [val_type_byte(v)? for v in vals]
  vec_of(parts)
}

pure encode_types(types: List[decode.FuncType]) -> Result[Bytes, EncodeError] {
  let parts = collect {
    for ft in types {
      let params = type_vec(ft.params)?
      let results = type_vec(ft.results)?
      yield bytes.concat([byte_vec([96])?, params, results])
    }
  }

  let payload = vec_of(parts)?
  section(1, payload)
}

pure encode_func_types(idxs: List[Int]) -> Result[Bytes, EncodeError] {
  var parts = [leb_u(i)? for i in idxs]
  let payload = vec_of(parts)?
  section(3, payload)
}

pure encode_memories(mems: List[decode.Memory]) -> Result[Bytes, EncodeError] {
  let parts = collect {
    for m in mems {
      let flags = leb_u(m.flags)?
      let min = leb_u(m.min)?
      if m.flags == 1 {
        let max = leb_u(m.max)?
        yield bytes.concat([flags, min, max])
      } else {
        yield bytes.concat([flags, min])
      }
    }
  }

  let payload = vec_of(parts)?
  section(5, payload)
}

pure encode_exports(exports: List[decode.Export]) -> Result[Bytes, EncodeError] {
  let parts = collect {
    for e in exports {
      let name_bytes = bytes.from_text(e.name)
      let name_part = bytes.concat([leb_u(name_bytes.len())?, name_bytes])
      let kind_byte: Int = if e.kind == .Func {
        0
      } else if e.kind == .Table {
        1
      } else if e.kind == .Mem {
        2
      } else {
        3
      }
      yield bytes.concat([name_part, byte_vec([kind_byte])?, leb_u(e.index)?])
    }
  }

  let payload = vec_of(parts)?
  section(7, payload)
}

pure encode_block_type(bt: decode.BlockType) -> Result[Bytes, EncodeError] {
  match bt {
    decode.Empty => byte_vec([64])?
    decode.Val(v) => val_type_byte(v)
    decode.Type(index) => leb_s(index)
  }
}

pure encode_memarg(arg: decode.MemArg) -> Result[Bytes, EncodeError] {
  bytes.concat([leb_u(arg.align)?, leb_u(arg.offset)?])
}

pure encode_instr(ins: decode.Instr) -> Result[Bytes, EncodeError] {
  match ins {
    decode.Unreachable => byte_vec([0])?
    decode.Nop => byte_vec([1])?
    decode.Block(bt) => bytes.concat([byte_vec([2])?, encode_block_type(bt)?])
    decode.Loop(bt) => bytes.concat([byte_vec([3])?, encode_block_type(bt)?])
    decode.If(bt) => bytes.concat([byte_vec([4])?, encode_block_type(bt)?])
    decode.Else => byte_vec([5])?
    decode.End => byte_vec([11])?
    decode.Br(d) => bytes.concat([byte_vec([12])?, leb_u(d)?])
    decode.BrIf(d) => bytes.concat([byte_vec([13])?, leb_u(d)?])
    decode.Return => byte_vec([15])?
    decode.Call(idx) => bytes.concat([byte_vec([16])?, leb_u(idx)?])
    decode.Drop => byte_vec([26])?
    decode.Select => byte_vec([27])?
    decode.LocalGet(idx) => bytes.concat([byte_vec([32])?, leb_u(idx)?])
    decode.LocalSet(idx) => bytes.concat([byte_vec([33])?, leb_u(idx)?])
    decode.LocalTee(idx) => bytes.concat([byte_vec([34])?, leb_u(idx)?])
    decode.GlobalGet(idx) => bytes.concat([byte_vec([35])?, leb_u(idx)?])
    decode.GlobalSet(idx) => bytes.concat([byte_vec([36])?, leb_u(idx)?])
    decode.I32Const(v) => bytes.concat([byte_vec([65])?, leb_s(v)?])
    decode.I64Const(v) => bytes.concat([byte_vec([66])?, leb_s(v)?])
    decode.F32Const(bits) => bytes.concat([byte_vec([67])?, float32_bits(bits)?])
    decode.F64Const(bits) => bytes.concat([byte_vec([68])?, float64_bits(bits)?])
    decode.I32Load(a) => mem_op(40, a)
    decode.I32Load8U(a) => mem_op(45, a)
    decode.I32Load8S(a) => mem_op(44, a)
    decode.I32Load16U(a) => mem_op(47, a)
    decode.I32Load16S(a) => mem_op(46, a)
    decode.I64Load(a) => mem_op(41, a)
    decode.I64Load8U(a) => mem_op(49, a)
    decode.I64Load8S(a) => mem_op(48, a)
    decode.I64Load16U(a) => mem_op(51, a)
    decode.I64Load16S(a) => mem_op(50, a)
    decode.I64Load32U(a) => mem_op(53, a)
    decode.I64Load32S(a) => mem_op(52, a)
    decode.F32Load(a) => mem_op(42, a)
    decode.F64Load(a) => mem_op(43, a)
    decode.I32Store(a) => mem_op(54, a)
    decode.I32Store8(a) => mem_op(58, a)
    decode.I32Store16(a) => mem_op(59, a)
    decode.I64Store(a) => mem_op(55, a)
    decode.I64Store8(a) => mem_op(60, a)
    decode.I64Store16(a) => mem_op(61, a)
    decode.I64Store32(a) => mem_op(62, a)
    decode.F32Store(a) => mem_op(56, a)
    decode.F64Store(a) => mem_op(57, a)
    decode.I32Add => byte_vec([106])?
    decode.I32Sub => byte_vec([107])?
    decode.I32Mul => byte_vec([108])?
    decode.I32DivS => byte_vec([109])?
    decode.I32DivU => byte_vec([110])?
    decode.I32RemS => byte_vec([111])?
    decode.I32RemU => byte_vec([112])?
    decode.I32And => byte_vec([113])?
    decode.I32Or => byte_vec([114])?
    decode.I32Xor => byte_vec([115])?
    decode.I32Shl => byte_vec([116])?
    decode.I32ShrS => byte_vec([117])?
    decode.I32ShrU => byte_vec([118])?
    decode.I32Eq => byte_vec([70])?
    decode.I32Ne => byte_vec([71])?
    decode.I32LtS => byte_vec([72])?
    decode.I32LtU => byte_vec([73])?
    decode.I32GtS => byte_vec([74])?
    decode.I32GtU => byte_vec([75])?
    decode.I32LeS => byte_vec([76])?
    decode.I32LeU => byte_vec([77])?
    decode.I32GeS => byte_vec([78])?
    decode.I32GeU => byte_vec([79])?
    decode.I32Eqz => byte_vec([69])?
    decode.I64Add => byte_vec([124])?
    decode.I64Sub => byte_vec([125])?
    decode.I64Mul => byte_vec([126])?
    decode.I64DivS => byte_vec([127])?
    decode.I64DivU => byte_vec([128])?
    decode.I64RemS => byte_vec([129])?
    decode.I64RemU => byte_vec([130])?
    decode.I64And => byte_vec([131])?
    decode.I64Or => byte_vec([132])?
    decode.I64Xor => byte_vec([133])?
    decode.I64Shl => byte_vec([134])?
    decode.I64ShrS => byte_vec([135])?
    decode.I64ShrU => byte_vec([136])?
    decode.I64Eq => byte_vec([81])?
    decode.I64Ne => byte_vec([82])?
    decode.I64LtS => byte_vec([83])?
    decode.I64LtU => byte_vec([84])?
    decode.I64GtS => byte_vec([85])?
    decode.I64GtU => byte_vec([86])?
    decode.I64LeS => byte_vec([87])?
    decode.I64LeU => byte_vec([88])?
    decode.I64GeS => byte_vec([89])?
    decode.I64GeU => byte_vec([90])?
    decode.I64Eqz => byte_vec([80])?
    decode.F32Add => byte_vec([146])?
    decode.F32Sub => byte_vec([147])?
    decode.F32Mul => byte_vec([148])?
    decode.F32Div => byte_vec([149])?
    decode.F32Min => byte_vec([150])?
    decode.F32Max => byte_vec([151])?
    decode.F32Abs => byte_vec([139])?
    decode.F32Neg => byte_vec([140])?
    decode.F64Add => byte_vec([160])?
    decode.F64Sub => byte_vec([161])?
    decode.F64Mul => byte_vec([162])?
    decode.F64Div => byte_vec([163])?
    decode.F64Min => byte_vec([164])?
    decode.F64Max => byte_vec([165])?
    decode.F64Abs => byte_vec([153])?
    decode.F64Neg => byte_vec([154])?
    decode.I32WrapI64 => byte_vec([167])?
    decode.I32TruncF32S => byte_vec([168])?
    decode.I32TruncF32U => byte_vec([169])?
    decode.I32TruncF64S => byte_vec([170])?
    decode.I32TruncF64U => byte_vec([171])?
    decode.I64ExtendI32S => byte_vec([172])?
    decode.I64ExtendI32U => byte_vec([173])?
    decode.I64TruncF32S => byte_vec([174])?
    decode.I64TruncF32U => byte_vec([175])?
    decode.I64TruncF64S => byte_vec([176])?
    decode.I64TruncF64U => byte_vec([177])?
    decode.F32ConvertI32S => byte_vec([178])?
    decode.F32ConvertI32U => byte_vec([179])?
    decode.F32ConvertI64S => byte_vec([180])?
    decode.F32ConvertI64U => byte_vec([181])?
    decode.F64ConvertI32S => byte_vec([183])?
    decode.F64ConvertI32U => byte_vec([184])?
    decode.F64ConvertI64S => byte_vec([185])?
    decode.F64ConvertI64U => byte_vec([186])?
    decode.F32DemoteF64 => byte_vec([182])?
    decode.F64PromoteF32 => byte_vec([187])?
    decode.I32ReinterpretF32 => byte_vec([188])?
    decode.F32ReinterpretI32 => byte_vec([190])?
    decode.I64ReinterpretF64 => byte_vec([189])?
    decode.F64ReinterpretI64 => byte_vec([191])?
    decode.I32Extend8S => byte_vec([192])?
    decode.I32Extend16S => byte_vec([193])?
    decode.I64Extend8S => byte_vec([194])?
    decode.I64Extend16S => byte_vec([195])?
    decode.I64Extend32S => byte_vec([196])?
    decode.MemorySize => byte_vec([63, 0])?
    decode.MemoryGrow => byte_vec([64, 0])?
    decode.BrTable(targets, default) => {
      let labels = vec_of([leb_u(d)? for d in targets])?
      bytes.concat([byte_vec([14])?, labels, leb_u(default)?])
    }
    decode.CallIndirect(type_index, table) => bytes.concat([byte_vec([17])?, leb_u(type_index)?, leb_u(table)?])
    decode.I32Clz => byte_vec([103])?
    decode.I32Ctz => byte_vec([104])?
    decode.I32Popcnt => byte_vec([105])?
    decode.I32Rotl => byte_vec([119])?
    decode.I32Rotr => byte_vec([120])?
    decode.I64Clz => byte_vec([121])?
    decode.I64Ctz => byte_vec([122])?
    decode.I64Popcnt => byte_vec([123])?
    decode.I64Rotl => byte_vec([137])?
    decode.I64Rotr => byte_vec([138])?
    decode.F32Eq => byte_vec([91])?
    decode.F32Ne => byte_vec([92])?
    decode.F32Lt => byte_vec([93])?
    decode.F32Gt => byte_vec([94])?
    decode.F32Le => byte_vec([95])?
    decode.F32Ge => byte_vec([96])?
    decode.F64Eq => byte_vec([97])?
    decode.F64Ne => byte_vec([98])?
    decode.F64Lt => byte_vec([99])?
    decode.F64Gt => byte_vec([100])?
    decode.F64Le => byte_vec([101])?
    decode.F64Ge => byte_vec([102])?
    decode.F32Ceil => byte_vec([141])?
    decode.F32Floor => byte_vec([142])?
    decode.F32Trunc => byte_vec([143])?
    decode.F32Nearest => byte_vec([144])?
    decode.F32Sqrt => byte_vec([145])?
    decode.F32Copysign => byte_vec([152])?
    decode.F64Ceil => byte_vec([155])?
    decode.F64Floor => byte_vec([156])?
    decode.F64Trunc => byte_vec([157])?
    decode.F64Nearest => byte_vec([158])?
    decode.F64Sqrt => byte_vec([159])?
    decode.F64Copysign => byte_vec([166])?
    decode.I32TruncSatF32S => byte_vec([252, 0])?
    decode.I32TruncSatF32U => byte_vec([252, 1])?
    decode.I32TruncSatF64S => byte_vec([252, 2])?
    decode.I32TruncSatF64U => byte_vec([252, 3])?
    decode.I64TruncSatF32S => byte_vec([252, 4])?
    decode.I64TruncSatF32U => byte_vec([252, 5])?
    decode.I64TruncSatF64S => byte_vec([252, 6])?
    decode.I64TruncSatF64U => byte_vec([252, 7])?
    decode.MemoryInit(segment) => bytes.concat([byte_vec([252, 8])?, leb_u(segment)?, byte_vec([0])?])
    decode.DataDrop(segment) => bytes.concat([byte_vec([252, 9])?, leb_u(segment)?])
    decode.MemoryCopy => byte_vec([252, 10, 0, 0])?
    decode.MemoryFill => byte_vec([252, 11, 0])?
    decode.TableInit(segment, table) => bytes.concat([byte_vec([252, 12])?, leb_u(segment)?, leb_u(table)?])
    decode.ElemDrop(segment) => bytes.concat([byte_vec([252, 13])?, leb_u(segment)?])
    decode.TableCopy(to, from) => bytes.concat([byte_vec([252, 14])?, leb_u(to)?, leb_u(from)?])
  }
}

pure mem_op(op: Int, arg: decode.MemArg) -> Result[Bytes, EncodeError] {
  bytes.concat([byte_vec([op])?, encode_memarg(arg)?])
}

pure float32_bits(bits: Int) -> Result[Bytes, EncodeError] {
  if let Ok(raw) = bytes.pack_le(bits, 4) {
    Ok(raw)
  } else {
    Err(BadInstr(67))
  }
}

pure float64_bits(bits: Int) -> Result[Bytes, EncodeError] {
  if let Ok(raw) = bytes.pack_signed(bits, 8, "little") {
    Ok(raw)
  } else {
    Err(BadInstr(68))
  }
}

pure encode_body(body: decode.FuncBody) -> Result[Bytes, EncodeError] {
  var i = 0
  let groups = collect {
    while i < body.locals.len() {
      var count = 1
      var j = i + 1
      while j < body.locals.len() and body.locals[j] == body.locals[i] {
        count = count + 1
        j = j + 1
      }

      yield bytes.concat([leb_u(count)?, val_type_byte(body.locals[i])?])
      i = j
    }
  }

  let locals_part = vec_of(groups)?
  var instr_parts = [encode_instr(ins)? for ins in body.instrs]
  let body_bytes = bytes.concat([locals_part, @instr_parts])
  bytes.concat([leb_u(body_bytes.len())?, body_bytes])
}

pure encode_code(bodies: List[decode.FuncBody]) -> Result[Bytes, EncodeError] {
  var parts = [encode_body(b)? for b in bodies]
  let payload = vec_of(parts)?
  section(10, payload)
}

pure limits(flags: Int, min: Int, max: Int) -> Result[Bytes, EncodeError] {
  let low = bytes.concat([byte_vec([flags])?, leb_u(min)?])
  if flags == 1 { bytes.concat([low, leb_u(max)?]) } else { low }
}

pure encode_tables(tables: List[decode.TableDef]) -> Result[Bytes, EncodeError] {
  let parts = [bytes.concat([byte_vec([112])?, limits(t.flags, t.min, t.max)?]) for t in tables]
  let payload = vec_of(parts)?
  section(4, payload)
}

pure encode_expr(instrs: List[decode.Instr]) -> Result[Bytes, EncodeError] {
  let parts = [encode_instr(ins)? for ins in instrs]
  bytes.concat([@parts, byte_vec([11])?])
}

pure encode_globals(globals: List[decode.GlobalDef]) -> Result[Bytes, EncodeError] {
  let parts = collect {
    for g in globals {
      let mutability = byte_vec([if g.mutable { 1 } else { 0 }])?
      yield bytes.concat([val_type_byte(g.vt)?, mutability, encode_expr(g.init)?])
    }
  }

  let payload = vec_of(parts)?
  section(6, payload)
}

pure element_item(func: Int, expression: Bool) -> Result[Bytes, EncodeError] {
  if ! expression {
    leb_u(func)
  } else if func < 0 {
    byte_vec([208, 112, 11])
  } else {
    bytes.concat([byte_vec([210])?, leb_u(func)?, byte_vec([11])?])
  }
}

# Active segments of table 0 use the short form.
pure encode_elements(elements: List[decode.Element]) -> Result[Bytes, EncodeError] {
  let parts = collect {
    for e in elements {
      let form = match e.mode {
        decode.Active => if e.table == 0 { 0 } else { 2 },
        decode.Passive => 1,
        decode.Declarative => 3,
      }
      yield byte_vec([form + (if e.expressions { 4 } else { 0 })])?
      yield leb_u(e.table)? when form == 2
      yield encode_expr(e.offset)? when e.mode == .Active
      yield byte_vec([if e.expressions { 112 } else { 0 }])? when form != 0
      yield vec_of([element_item(f, e.expressions)? for f in e.funcs])?
    }
  }

  section(9, bytes.concat([leb_u(elements.len())?, @parts]))
}

pure encode_data(segments: List[decode.Data]) -> Result[Bytes, EncodeError] {
  let parts = collect {
    for d in segments {
      let active = d.mode == .Active
      yield byte_vec([if active { 0 } else { 1 }])?
      yield encode_expr(d.offset)? when active
      yield leb_u(d.bytes.len())?
      yield d.bytes
    }
  }

  section(11, bytes.concat([leb_u(segments.len())?, @parts]))
}

pure customs(m: decode.WasmModule, after: Int) -> Result[Bytes, EncodeError] {
  let parts = [
    section(0, bytes.concat([leb_u(custom.name.byte_len())?, bytes.from_text(custom.name), custom.content]))?
    for custom in m.customs
    if custom.after == after
  ]
  Ok(bytes.concat(parts))
}

## Encodes a decoded module back to binary form. Custom sections keep their places.
export pure encode(m: decode.WasmModule) -> Result[Bytes, EncodeError] {
  let parts = collect {
    yield byte_vec([0, 97, 115, 109, 1, 0, 0, 0])?
    yield customs(m, 0)?
    yield encode_types(m.types)? unless m.types.is_empty()

    yield customs(m, 1)?
    # An empty import section is not written again.
    yield customs(m, 2)?
    yield encode_func_types(m.func_types)? unless m.func_types.is_empty()

    yield customs(m, 3)?
    yield encode_tables(m.tables)? unless m.tables.is_empty()

    yield customs(m, 4)?
    yield encode_memories(m.memories)? unless m.memories.is_empty()

    yield customs(m, 5)?
    yield encode_globals(m.globals)? unless m.globals.is_empty()

    yield customs(m, 6)?
    yield encode_exports(m.exports)? unless m.exports.is_empty()

    yield customs(m, 7)?
    if let func = m.start { yield section(8, leb_u(func)?)? }

    yield customs(m, 8)?
    yield encode_elements(m.elements)? unless m.elements.is_empty()

    yield customs(m, 9)?
    yield section(12, leb_u(m.data.len())?)? when m.has_data_count

    yield customs(m, 12)?
    yield encode_code(m.bodies)? unless m.bodies.is_empty()

    yield customs(m, 10)?
    yield encode_data(m.data)? unless m.data.is_empty()

    yield customs(m, 11)?
  }

  Ok(bytes.concat(parts))
}
