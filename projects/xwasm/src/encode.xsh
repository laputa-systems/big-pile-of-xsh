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

pure append_vec(parts: List[Bytes], b: Bytes) -> List[Bytes] {
  parts + [b]
}

pure join(parts: List[Bytes]) -> Bytes {
  var out: List[Int] = []
  for part in parts {
    var i: Int = 0
    while i < part.len() {
      out = out + [part.byte_at(i) ?? 0]
      i = i + 1
    }
  }

  match bytes.from_ints(out) {
    Ok(b) => b
    else => bytes.from_text("")
  }
}

pure byte_vec(vals: List[Int]) -> Result[Bytes, EncodeError] {
  match bytes.from_ints(vals) {
    Ok(b) => Ok(b)
    else => Err(BadInstr(0))
  }
}

pure leb_u(n: Int) -> Result[Bytes, EncodeError] {
  match leb.encode_u(n) {
    Ok(b) => Ok(b)
    else => Err(BadInstr(n))
  }
}

pure leb_s(n: Int) -> Result[Bytes, EncodeError] {
  match leb.encode_s(n) {
    Ok(b) => Ok(b)
    else => Err(BadInstr(n))
  }
}

pure section(id: Int, payload: Bytes) -> Result[Bytes, EncodeError] {
  match leb_u(payload.len()) {
    Ok(sz) => {
      match bytes.from_ints([id]) {
        Ok(h) => Ok(join([h, sz, payload]))
        else => Err(BadInstr(id))
      }
    }
    Err(_) => Err(BadInstr(id))
  }
}

pure vec_of(parts: List[Bytes]) -> Result[Bytes, EncodeError] {
  match leb_u(parts.len()) {
    Ok(count) => Ok(join([count] + parts))
    Err(_) => Err(BadInstr(0))
  }
}

pure val_type_byte(v: decode.ValType) -> Result[Bytes, EncodeError] {
  match v {
    decode.I32 => byte_vec([127])?
    decode.I64 => byte_vec([126])?
    decode.F32 => byte_vec([125])?
    decode.F64 => byte_vec([124])?
    decode.V128 => byte_vec([128])?
    decode.FuncRef => byte_vec([129])?
    decode.ExternRef => byte_vec([130])?
  }
}

pure type_vec(vals: List[decode.ValType]) -> Result[Bytes, EncodeError] {
  var parts: List[Bytes] = []
  for v in vals {
    parts = parts + [val_type_byte(v)?]
  }

  vec_of(parts)
}

pure encode_types(types: List[decode.FuncType]) -> Result[Bytes, EncodeError] {
  var parts: List[Bytes] = []
  for ft in types {
    let params = type_vec(ft.params)?
    let results = type_vec(ft.results)?
    parts = parts + [join([byte_vec([96])?, params, results])]
  }

  let payload = vec_of(parts)?
  section(1, payload)
}

pure encode_func_types(idxs: List[Int]) -> Result[Bytes, EncodeError] {
  var parts: List[Bytes] = []
  for i in idxs {
    parts = parts + [leb_u(i)?]
  }

  let payload = vec_of(parts)?
  section(3, payload)
}

pure encode_memories(mems: List[decode.Memory]) -> Result[Bytes, EncodeError] {
  var parts: List[Bytes] = []
  for m in mems {
    let flags = leb_u(m.flags)?
    let min = leb_u(m.min)?
    if m.flags == 1 {
      let max = leb_u(m.max)?
      parts = parts + [join([flags, min, max])]
    } else {
      parts = parts + [join([flags, min])]
    }
  }

  let payload = vec_of(parts)?
  section(5, payload)
}

pure encode_exports(exports: List[decode.Export]) -> Result[Bytes, EncodeError] {
  var parts: List[Bytes] = []
  for e in exports {
    let name_bytes = bytes.from_text(e.name)
    let name_part = join([leb_u(name_bytes.len())?, name_bytes])
    let kind_byte: Int = if e.kind == decode.Func {
      0
    } else if e.kind == decode.Table {
      1
    } else if e.kind == decode.Mem {
      2
    } else {
      3
    }
    parts = parts + [join([name_part, byte_vec([kind_byte])?, leb_u(e.index)?])]
  }

  let payload = vec_of(parts)?
  section(7, payload)
}

pure encode_block_type(bt: decode.BlockType) -> Result[Bytes, EncodeError] {
  match bt {
    decode.Empty => byte_vec([64])?
    decode.Val(v) => val_type_byte(v)
  }
}

pure encode_memarg(arg: decode.MemArg) -> Result[Bytes, EncodeError] {
  join([leb_u(arg.align)?, leb_u(arg.offset)?])
}

pure encode_instr(ins: decode.Instr) -> Result[Bytes, EncodeError] {
  match ins {
    decode.Unreachable => byte_vec([0])?
    decode.Nop => byte_vec([1])?
    decode.Block(bt) => join([byte_vec([2])?, encode_block_type(bt)?])
    decode.Loop(bt) => join([byte_vec([3])?, encode_block_type(bt)?])
    decode.If(bt) => join([byte_vec([4])?, encode_block_type(bt)?])
    decode.Else => byte_vec([5])?
    decode.End => byte_vec([11])?
    decode.Br(d) => join([byte_vec([12])?, leb_u(d)?])
    decode.BrIf(d) => join([byte_vec([13])?, leb_u(d)?])
    decode.Return => byte_vec([15])?
    decode.Call(idx) => join([byte_vec([16])?, leb_u(idx)?])
    decode.Drop => byte_vec([26])?
    decode.Select => byte_vec([27])?
    decode.LocalGet(idx) => join([byte_vec([32])?, leb_u(idx)?])
    decode.LocalSet(idx) => join([byte_vec([33])?, leb_u(idx)?])
    decode.LocalTee(idx) => join([byte_vec([34])?, leb_u(idx)?])
    decode.GlobalGet(idx) => join([byte_vec([35])?, leb_u(idx)?])
    decode.GlobalSet(idx) => join([byte_vec([36])?, leb_u(idx)?])
    decode.I32Const(v) => join([byte_vec([65])?, leb_s(v)?])
    decode.I64Const(v) => join([byte_vec([66])?, leb_s(v)?])
    decode.F32Const(bits) => join([byte_vec([67])?, byte_vec(f32_bytes(bits))?])
    decode.F64Const(bits) => join([byte_vec([68])?, byte_vec(f64_bytes(bits))?])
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
    decode.I32Eq => byte_vec([69])?
    decode.I32Ne => byte_vec([70])?
    decode.I32LtS => byte_vec([72])?
    decode.I32LtU => byte_vec([73])?
    decode.I32GtS => byte_vec([74])?
    decode.I32GtU => byte_vec([75])?
    decode.I32LeS => byte_vec([76])?
    decode.I32LeU => byte_vec([77])?
    decode.I32GeS => byte_vec([78])?
    decode.I32GeU => byte_vec([79])?
    decode.I32Eqz => byte_vec([71])?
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
    decode.F32Abs => byte_vec([142])?
    decode.F32Neg => byte_vec([143])?
    decode.F64Add => byte_vec([160])?
    decode.F64Sub => byte_vec([161])?
    decode.F64Mul => byte_vec([162])?
    decode.F64Div => byte_vec([163])?
    decode.F64Min => byte_vec([164])?
    decode.F64Max => byte_vec([165])?
    decode.F64Abs => byte_vec([166])?
    decode.F64Neg => byte_vec([167])?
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
    decode.F64ConvertI32S => byte_vec([182])?
    decode.F64ConvertI32U => byte_vec([183])?
    decode.F64ConvertI64S => byte_vec([184])?
    decode.F64ConvertI64U => byte_vec([185])?
    decode.F32DemoteF64 => byte_vec([186])?
    decode.F64PromoteF32 => byte_vec([187])?
    decode.I32ReinterpretF32 => byte_vec([188])?
    decode.F32ReinterpretI32 => byte_vec([189])?
    decode.I64ReinterpretF64 => byte_vec([190])?
    decode.F64ReinterpretI64 => byte_vec([191])?
    decode.I32Extend8S => byte_vec([192])?
    decode.I32Extend16S => byte_vec([193])?
    decode.I64Extend8S => byte_vec([194])?
    decode.I64Extend16S => byte_vec([195])?
    decode.I64Extend32S => byte_vec([196])?
    decode.MemorySize => byte_vec([63])?
    decode.MemoryGrow => byte_vec([64])?
  }
}

pure mem_op(op: Int, arg: decode.MemArg) -> Result[Bytes, EncodeError] {
  join([byte_vec([op])?, encode_memarg(arg)?])
}

pure f32_bytes(bits: Int) -> List[Int] {
  [bits % 256, bits / 256 % 256, bits / 65536 % 256, bits / 16777216 % 256]
}

pure f64_bytes(bits: Int) -> List[Int] {
  var out: List[Int] = []
  var v: Int = bits
  var i: Int = 0
  while i < 8 {
    out = out + [(v % 256 + 256) % 256]
    v = v / 256
    i = i + 1
  }

  out
}

pure encode_body(body: decode.FuncBody) -> Result[Bytes, EncodeError] {
  var groups: List[Bytes] = []
  var i: Int = 0
  while i < body.locals.len() {
    var count: Int = 1
    var j: Int = i + 1
    while j < body.locals.len() and body.locals[j] == body.locals[i] {
      count = count + 1
      j = j + 1
    }

    groups = groups + [join([leb_u(count)?, val_type_byte(body.locals[i])?])]
    i = j
  }

  let locals_part = vec_of(groups)?
  var instr_parts: List[Bytes] = []
  for ins in body.instrs {
    instr_parts = instr_parts + [encode_instr(ins)?]
  }

  let body_bytes = join([locals_part] + instr_parts)
  join([leb_u(body_bytes.len())?, body_bytes])
}

pure encode_code(bodies: List[decode.FuncBody]) -> Result[Bytes, EncodeError] {
  var parts: List[Bytes] = []
  for b in bodies {
    parts = parts + [encode_body(b)?]
  }

  let payload = vec_of(parts)?
  section(10, payload)
}

## Encodes a decoded module back to binary form.
export pure encode(m: decode.WasmModule) -> Result[Bytes, EncodeError] {
  var parts: List[Bytes] = []
  parts = parts + [byte_vec([0, 97, 115, 109, 1, 0, 0, 0])?]
  if m.types.len() > 0 {
    parts = parts + [encode_types(m.types)?]
  }

  if m.func_types.len() > 0 {
    parts = parts + [encode_func_types(m.func_types)?]
  }

  if m.memories.len() > 0 {
    parts = parts + [encode_memories(m.memories)?]
  }

  if m.exports.len() > 0 {
    parts = parts + [encode_exports(m.exports)?]
  }

  if m.bodies.len() > 0 {
    parts = parts + [encode_code(m.bodies)?]
  }

  Ok(join(parts))
}
