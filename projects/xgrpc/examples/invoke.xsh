##! Calls a method of a gRPC service with JSON messages, one on each line of standard input,
##! and prints the answers in the same form.
##! Usage: xsh examples/invoke.xsh DESCRIPTOR_SET PORT /package.Service/Method
##! DESCRIPTOR_SET is what `protoc --include_imports --descriptor_set_out` writes.
##! A status other than OK goes to standard error, with exit code 1.

use net
use xgrpc.protojson
use xgrpc.rpc
use xgrpc.schema
use xgrpc.typed

pure method_of(pool: schema.Pool, path: Str) -> schema.Method? {
  let parts = path.split("/")
  return null when parts.len() != 3 or parts[1] not in pool.services
  for method in pool.services[parts[1]].methods {
    return method when method.name == parts[2]
  }

  null
}

cli main(set: Path, port: Int, path: Str, host = "127.0.0.1", ca = p"", secure = false, timeout_ms = 10000) [
  fs,
  net,
  env,
  time,
  error,
  io,
] {
  let pool = schema.load(set.read_bytes()?)?
  guard let method = method_of(pool, path) else { fail f"no method {path}" }
  let messages: List[Bytes] = collect {
    for line in io.stdin_text()?.lines() {
      yield typed.encode(pool, protojson.decode(pool, method.input, line)?)? when line.trim() != ""
    }
  }

  fail f"{path} takes one message" when ! method.client_streaming and messages.len() != 1

  let sock = net.connect(host, port, timeout: 5s)?
  if secure { sock.tls_connect(host, ca_certificate: ca, timeout: 5s, alpn: ["h2"]) }
  let conn = sock.http2_client()?
  match rpc.call(conn, f"{host}:{port}", path, messages, timeout_ms:) {
    Ok(reply) => {
      for message in reply.messages { print (protojson.encode(pool, typed.decode(pool, method.output, message)?)?) }
    }
    Err(.Refused {status: {code, message}, ..}) => {
      eprint f"status {code}: {message}"
      exit 1
    }
    Err(problem) => fail problem.message
  }
}
