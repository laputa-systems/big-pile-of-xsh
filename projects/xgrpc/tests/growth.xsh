##! Decoding takes memory traffic in proportion to the input, for each way in
##! which a message can repeat. Allocated bytes are counted, not time, so the
##! result does not depend on the machine's load. A list or map that is copied
##! on every append shows up as growth with the square of the count. A store
##! that only walks the collection (FB-30) allocates nothing and is not seen.

use json

type Counter = {alloc_bytes: Int}

type Stats = {execution: Counter}

const COUNT = 400

proc allocated(
  xsh_bin: Path,
  dir: Path,
  stats: Path,
  mode: Str,
  count: Int,
) [fs, process, env, error, io] -> Result[Int, Error] {
  let xsht = xsh_bin.parent() / p"xsht"
  let _ = cd (dir) { run.text ${xsht} runtime-stats --json ${stats} fixtures/growth.xsh -- ${mode} ${count} }?
  let report = json.decode(stats.read_text()?)?.require(Stats)?
  Ok(report.execution.alloc_bytes)
}

test decode_growth_is_linear { |ctx|
  let modes = [
    "unpacked",
    "packed",
    "unknown",
    "merged",
    "merged member",
    "replaced member",
    "messages",
    "map",
    "merged group",
    "json numbers",
    "json objects",
    "json map",
    "json escapes",
  ]
  for mode in modes {
    let sizes = [
      allocated(ctx.xsh_bin, ctx.core_dir, ctx.temp_root / p"stats.json", mode, count)?
      for count in [COUNT, 2 * COUNT, 4 * COUNT]
    ]
    # Twice for linear growth, four times for quadratic growth.
    let first = sizes[1] - sizes[0]
    let second = sizes[2] - sizes[1]
    assert second * 10 < first * 22, f"{mode}: {first} then {second} bytes"
  }
}
