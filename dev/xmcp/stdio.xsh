##! Call a stdio server one request at a time. Usage: stdio.xsh CALLS
##! BENCH_RUNNER names the executable that runs both this client and the server in
##! $XMCP_SOURCE/fixtures/bench.xsh. With BENCH_SERVER_STATS, the server runs under
##! its sibling xsht runtime-stats and writes its statistics to that file.

use mcp.client

type Block = {type: Str, text: Str}

let calls = args[0] as Int
let runner = e"BENCH_RUNNER"?
let source = e"XMCP_SOURCE"?
let script = f"{source}/fixtures/bench.xsh"
let command = if let Ok(stats) = e"BENCH_SERVER_STATS" {
  [f"{fp"{runner}".parent()}/xsht", "runtime-stats", "--json", stats, script]
} else {
  [runner, script]
}

let connection = client.start(command, client.options("bench", "1"))?
for index in range(calls) {
  let result = client.call(connection, "greet", {name: f"n{index}"})?
  let blocks = result.get("content")?.require(List[Block])?
  let text = blocks[0].text
  assert blocks.len() == 1 and text == f"Hello, n{index}!"
  print $text
}

client.close(connection)
