##! Answer tools/call requests in process. Usage: dispatch.xsh TOOLS CALLS
##! Each call goes through the decoder, the dispatcher and the encoder, and its
##! reply is written to standard output.

use bytes
use json
use mcp
use mcp.dispatch
use mcp.link
use mcp.protocol
use random
use unix

const meta = """"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"bench","version":"1"},"io.modelcontextprotocol/clientCapabilities":{}}"""

type Greet = {name: Str}

proc greet(call: mcp.Call) -> Result[Map[Any], Error] {
  let args = call.args.require(Greet)?
  Ok(mcp.text(f"{call.name} greets {args.name}"))
}

let tools = args[0] as Int
let calls = args[1] as Int
let names: List[Str] = collect {
  for index in range(tools) { yield f"tool-{index}" }
}
let declared = names |> map { |name| mcp.tool(name, "Greets", greet, input: json.schema(Greet)) }
let server = mcp.server("bench", "1.0.0", tools: declared)
let registry = dispatch.prepare(server, random.secure_bytes(32)?)?
for index in range(calls) {
  let line = f"""{{"jsonrpc":"2.0","id":{index},"method":"tools/call","params":{{{meta},"name":"{names[index % tools]}","arguments":{{"name":"n{index}"}}}}}}"""
  let request = protocol.decode(line)
  let reply = protocol.metadata_refusal(request) ?? dispatch.answer(registry, request, .Detached)?
  unix.write_all_fd(1, bytes.from_text(json.encode(reply)? + "\n"))
}
