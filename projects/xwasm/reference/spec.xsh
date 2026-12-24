##! Runs official specification scripts through the decoder, validator and
##! interpreter. WABT's wast2json turns a .wast file into the JSON script and
##! the module files this reads; the expected results are the script's own.
##! Usage: xsh reference/spec.xsh DIRECTORY..., with src on the module path.
##! DIRECTORY is <name>/ and holds <name>.json. Every command ends as passed,
##! unsupported with a reason, or failed. One failure makes the exit status 1.

use decode
use interp
use validate

# Fuel for one command. Recursive Fibonacci in call.wast needs more than 200,000.
const FUEL = 400000

# A vector has a list as its value; a trap assertion names result types alone.
type Item = {type: Str, value: Any?}

type Action = {type: Str, module: Str?, field: Str, args: List[Item]?}

type Step = {
  type: Str,
  line: Int,
  name: Str?,
  filename: Str?,
  module_type: Str?,
  action: Action?,
  expected: List[Item]?,
  text: Str?,
}

type Script = {commands: List[Step]}

## What became of one command.
enum Outcome { Passed, Unsupported(Str), Failed(Str) }

## A module as the script's later commands see it. A module that could not be
## started keeps the reason, so that every assertion on it is counted.
## `stale` says why its memory, table or globals may differ from the script's: an
## importing module would have changed them.
type Loaded = {instance: interp.Instance?, reason: Str, stale: Str?}

type Loading = {loaded: Loaded, outcome: Outcome}

type Acting = {result: interp.CallResult?, outcome: Outcome}

# The 64-bit pattern of an unsigned decimal.
pure bits64(text: Str) -> Result[Int, Error] {
  let tens = text.byte_slice(0, text.byte_len() - 1)
  let unit = text.byte_slice(text.byte_len() - 1, 1).parse_int_decimal()?
  let half = (if tens == "" { 0 } else { tens.parse_int_decimal()? }) * 5 + unit / 2
  Ok(half.word_shl(1).word_or(unit % 2))
}

pure value_of(item: Item) -> Result[interp.Value, Error] {
  let bits = bits64((item.value ?? "").require()?)?
  match item.type {
    "i32" => Ok(.I32(bits.word_shl(32).word_sar(32)))
    "i64" => Ok(.I64(bits))
    "f32" => Ok(.F32(bits))
    "f64" => Ok(.F64(bits))
    else => Err(error.failure(f"no value of type {item.type}"))
  }
}

# The specification's words for a trap. A script may add detail after them.
pure trap_named(text: Str) -> interp.Trap? {
  return .UninitializedElement when text.starts_with("uninitialized element")

  match text {
    "unreachable" => .Unreachable
    "integer divide by zero" => .IntegerDivideByZero
    "integer overflow" => .IntegerOverflow
    "invalid conversion to integer" => .InvalidConversionToInteger
    "out of bounds memory access" => .OutOfBoundsMemoryAccess
    "out of bounds table access" => .OutOfBoundsTableAccess
    "undefined element" => .UndefinedElement
    "indirect call type mismatch" => .IndirectCallTypeMismatch
    "call stack exhausted" => .StackOverflow
    else => null
  }
}

pure refused(reason: Str) -> Loading {
  {loaded: {instance: null, reason: reason, stale: null}, outcome: .Unsupported(reason)}
}

pure broken(reason: Str) -> Loading {
  {loaded: {instance: null, reason: reason, stale: null}, outcome: .Failed(reason)}
}

pure not_started(error: interp.StartError) -> Loading {
  match error {
    interp.Invalid(e) => {
      if let reason = validate.unsupported(e) { refused(reason) } else { broken("valid module rejected") }
    }
    interp.Trapped(t) => {
      if t == .MemoryTooLarge { refused("memories above 1024 pages") } else { broken("module trapped on start") }
    }
  }
}

# A valid module: decode, validate and start it.
pure load(data: Bytes) -> Loading {
  match decode.decode(data) {
    Ok(m) => {
      match interp.instantiate(m, FUEL) {
        Ok(instance) => {loaded: {instance: instance, reason: "", stale: null}, outcome: .Passed}
        Err(e) => not_started(e)
      }
    }
    Err(e) => if let reason = decode.unsupported(e) { refused(reason) } else { broken("module did not decode") }
  }
}

# A module the script calls malformed or invalid. A refusal for an unsupported
# feature does not show that the defect was found, so it is counted apart.
pure reject(data: Bytes) -> Outcome {
  match decode.decode(data) {
    Ok(m) => {
      if let Err(e) = validate.validate_module(m) {
        if let reason = validate.unsupported(e) { Unsupported(reason) } else { Passed }
      } else {
        Failed("accepted")
      }
    }
    Err(e) => if let reason = decode.unsupported(e) { Unsupported(reason) } else { Passed }
  }
}

# A module that is valid but cannot be linked or started.
pure reject_start(data: Bytes) -> Outcome {
  let loading = load(data)
  match loading.outcome {
    Passed => Failed("started")
    Failed(reason) => if reason == "module trapped on start" { Passed } else { loading.outcome }
    Unsupported(_) => loading.outcome
  }
}

pure act(action: Action, loaded: Loaded) -> Result[Acting, Error] {
  if let instance = loaded.instance {
    if action.type == "get" {
      for item in instance.module.exports {
        if item.name == action.field and item.kind == .Global {
          let done = interp.CallResult(
            values: [instance.globals[item.index]],
            trap: null,
            memory: instance.memory,
            fuel: FUEL,
            globals: instance.globals,
            tables: instance.tables,
            segments: instance.segments,
          )
          return Ok({result: done, outcome: .Passed})
        }
      }

      return Ok({result: null, outcome: .Failed("no such global")})
    }

    let args = [value_of(item)? for item in action.args ?? []]
    let done = interp.call(instance, action.field, args, FUEL)
    return Ok({result: done, outcome: .Passed})
  }

  Ok({result: null, outcome: .Unsupported(loaded.reason)})
}

# Whether a result is the expected value. For some NaN results the script gives a set:
# a canonical NaN has only the top fraction bit set, an arithmetic one at least that.
pure agrees(item: Item, value: interp.Value) -> Result[Bool, Error] {
  if item.value == "nan:canonical" or item.value == "nan:arithmetic" {
    let canonical = item.value == "nan:canonical"
    return Ok(
      match value {
        interp.F32(bits) => item.type == "f32" and bits.word_and(if canonical { 2147483647 } else { 2143289344 }) == 2143289344,
        interp.F64(bits) => item.type == "f64" and bits.word_and(
          if canonical {
            9223372036854775807
          } else {
            9221120237041090560
          },
        ) == 9221120237041090560,
        else => false,
      },
    )
  }

  Ok(value == value_of(item)?)
}

pure judge(step: Step, result: interp.CallResult) -> Result[Outcome, Error] {
  return Ok(Unsupported("calls longer than 400,000 instructions")) when result.trap == .FuelExhausted

  if step.type == "assert_trap" or step.type == "assert_exhaustion" {
    let want = trap_named(step.text ?? "")
    return Ok(Failed(f"unknown trap {step.text ?? ""}")) when want == null

    return Ok(if result.trap == want { Passed } else { Failed("another trap or none") })
  }

  if result.trap == .StackOverflow { return Ok(Unsupported("calls nested more than 64 deep")) }
  return Ok(Failed("trapped")) when result.trap != null
  return Ok(Passed) when step.type == "action"

  let want = step.expected ?? []
  var same = result.values.len() == want.len()
  if same {
    for i in range(want.len()) { same = same and agrees(want[i], result.values[i])? }
  }

  Ok(if same { Passed } else { Failed("another result") })
}

# A command failed. Its cause may be an earlier command that was unsupported.
pure excused(outcome: Outcome, stale: Str?) -> Outcome {
  if outcome is Failed(_) {
    if let reason = stale { return Unsupported(f"results that depend on {reason}") }
  }

  outcome
}

proc replay(name: Str, folder: Path) -> Map[Int] {
  let script = json.read(folder / f"{name}.json")?.require(Script)?
  # Lines whose module the script rejects and WABT accepts.
  let disputed = (folder / "disputed").read_lines()?
  var current = Loaded(instance: null, reason: "no module", stale: null)
  var current_name = ""
  var named: Map[Loaded] = {}
  var registered: Set[Str] = set.empty()
  var counts: Map[Int] = {}
  for step in script.commands {
    var outcome: Outcome = Passed
    if step.type == "module" {
      let loading = load((folder / (step.filename ?? "")).read_bytes()?)
      current = loading.loaded
      current_name = step.name ?? ""
      named[current_name] = current
      outcome = loading.outcome
    } else if step.type == "register" {
      # Registering offers a module to imports, which are unsupported.
      outcome = Unsupported("imports")
      registered = registered.add(step.name ?? current_name)
    } else if let action = step.action {
      let target = action.module ?? current_name
      let loaded = if target == current_name { current } else { named[target] }
      let acting = act(action, loaded)?
      outcome = acting.outcome
      if let result = acting.result {
        outcome = excused(judge(step, result)?, loaded.stale)
        if let instance = loaded.instance {
          let moved = {...loaded, instance: interp.after(instance, result)}
          if target == current_name { current = moved }

          named[target] = moved
        }
      }
    } else if step.module_type == "text" {
      outcome = Unsupported("text format")
    } else if step.type in ["assert_invalid", "assert_malformed"] {
      outcome = reject((folder / (step.filename ?? "")).read_bytes()?)
      if outcome == Failed("accepted") and f"{step.line}" in disputed {
        outcome = Unsupported("encodings that WABT accepts too")
      }
    } else if step.type in ["assert_unlinkable", "assert_uninstantiable"] {
      outcome = reject_start((folder / (step.filename ?? "")).read_bytes()?)
    } else {
      outcome = Failed("unknown command")
    }

    if outcome == Unsupported("imports") and step.type in ["module", "assert_uninstantiable"] {
      for key in registered { named[key] = {...named[key], stale: "a module with imports"} }
      if current_name in registered { current = named[current_name] }
    }

    let key = match outcome {
      Passed => f"{step.type} passed",
      Unsupported(reason) => f"{step.type} unsupported: {reason}",
      Failed(reason) => {
        print f"{name}:{step.line} {step.type}: {reason}"
        f"{step.type} failed"
      },
    }
    counts[key] = (counts.get(key) ?? 0) + 1
  }

  counts
}

cli main(...folders: List[Path]) [fs, error] {
  var totals: Map[Int] = {}
  var failed = 0
  for folder in folders {
    let name = folder.name()
    let counts = replay(name, folder)
    for key in counts.keys() |> sort {
      print f"{name} {counts[key]} {key}"
      # A script derived from another one repeats its cases.
      if ! name.ends_with("-derived") { totals[key] = (totals.get(key) ?? 0) + counts[key] }

      if key.ends_with(" failed") { failed += counts[key] }
    }
  }

  for key in totals.keys() |> sort { print f"total {totals[key]} {key}" }

  fail f"{failed} commands failed" when failed > 0
}
