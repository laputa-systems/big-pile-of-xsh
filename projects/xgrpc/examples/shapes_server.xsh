##! Serves the Shapes service of fixtures/typed/lane3.proto on a local port, with typed
##! messages made from the descriptor set alone. It serves one connection at a time and
##! answers a call once all its messages are there.
##! Usage: xsh examples/shapes_server.xsh DESCRIPTOR_SET

use net
use xgrpc.frame
use xgrpc.message
use xgrpc.rpc
use xgrpc.schema
use xgrpc.typed

## A call whose messages are still coming in.
type Call = {path: Str, headers: List[rpc.Header], state: rpc.Inbound, messages: List[Bytes]}

const LIMIT = 4194304

const PRESENCE = "xgrpc.lane3.Presence"

const SHAPE = "xgrpc.lane2.Shape"

pure number(pool: schema.Pool, item: typed.Message, name: Str) -> Result[Int, typed.TypedError] {
  if let value = typed.get(pool, item, name)? {
    if let .Scalar(.Number(found)) = value { return Ok(found) }
  }

  Ok(0)
}

pure title(pool: schema.Pool, wish: typed.Message) -> Result[Str, typed.TypedError] {
  if let value = typed.get(pool, wish, "implicit_text")? {
    if let .Scalar(.Text(found)) = value { return Ok(found) when found != "" }
  }

  fail .MissingRequired(field: "implicit_text")
}

# A shape with as many points as asked for, all at the one given.
pure shape(pool: schema.Pool, wish: typed.Message, name: Str) -> Result[typed.Message, typed.TypedError] {
  let made = typed.with_field(pool, typed.empty(pool, SHAPE)?, "name", .Scalar(.Text(name)))?
  guard let point = typed.get(pool, wish, "point")? else { return Ok(made) }
  let points = [point for _ in range(number(pool, wish, "implicit_int")?)]
  typed.with_field(pool, typed.with_field(pool, made, "center", point)?, "points", .Items(points))
}

pure point_count(pool: schema.Pool, item: typed.Message) -> Result[Int, typed.TypedError] {
  if let value = typed.get(pool, item, "points")? {
    if let .Items(points) = value { return Ok(points.len()) }
  }

  Ok(0)
}

pure answers(pool: schema.Pool, name: Str, inputs: List[typed.Message]) -> Result[List[typed.Message], typed.TypedError] {
  match name {
    "Get" => Ok([shape(pool, inputs[0], title(pool, inputs[0])?)?])
    "Watch" => {
      let label = title(pool, inputs[0])?
      Ok([shape(pool, inputs[0], f"{label} {i}")? for i in range(number(pool, inputs[0], "explicit_int")?)])
    }
    "Upload" => {
      let counts = [point_count(pool, item)? for item in inputs]
      let total = typed.with_field(pool, typed.empty(pool, PRESENCE)?, "implicit_int", .Scalar(.Number(counts |> sum)))?
      let each: List[typed.Value] = [.Scalar(.Unsigned(0, count)) for count in counts]
      Ok([typed.with_field(pool, total, "packed", .Items(each))?])
    }
    else => Ok(inputs)
  }
}

# The status of a request that cannot be read or answered.
pure status_of(problem: typed.TypedError) -> rpc.RpcStatus {
  match problem {
    typed.TypedError.MissingRequired {field} => rpc.RpcStatus(3, f"{field} is missing")
    typed.TypedError.TooLarge {limit} => rpc.RpcStatus(8, f"the answer is longer than {limit} bytes")
    else => rpc.RpcStatus(13, problem.message)
  }
}

# The answers to typed messages, encoded and framed.
pure body(pool: schema.Pool, method: schema.Method, messages: List[Bytes]) -> Result[Bytes, typed.TypedError] {
  let inputs = [typed.decode(pool, method.input, data)? for data in messages]
  let framed = [
    frame.encode_message(typed.encode(pool, item)?, LIMIT) ?? { |_| fail .TooLarge(limit: LIMIT) }
    for item in answers(pool, method.name, inputs)?
  ]
  Ok(bytes.concat(framed))
}

# What a call whose messages are all there is answered with.
pure run_call(pool: schema.Pool, call: Call) -> Result[Bytes, rpc.RpcError] {
  let methods = [method for method in pool.services["xgrpc.lane3.Shapes"].methods if call.path == f"/xgrpc.lane3.Shapes/{method.name}"]
  fail .Refused(rpc.RpcStatus(12, f"unknown method {call.path}"), []) when methods.is_empty()
  let method = methods[0]
  fail .Refused(rpc.RpcStatus(13, "the call takes one message"), []) when ! method.client_streaming and call.messages.len() != 1
  Ok(body(pool, method, call.messages) ?? { |problem| fail .Refused(status_of(problem), []) })
}

proc answer(conn: Http2Connection, pool: schema.Pool, id: Int, call: Call) -> Result[Unit, NetError] {
  match run_call(pool, call) {
    Ok(data) => {
      conn.send(id, data, timeout: 10s)
      conn.send_trailers(id, rpc.status_trailers(rpc.RpcStatus(0, "")))
    }
    Err(.Refused {status, ..}) => conn.send_trailers(id, rpc.status_trailers(status))
    Err(problem) => conn.send_trailers(id, rpc.status_trailers(rpc.RpcStatus(13, problem.message)))
  }
}

proc serve(conn: Http2Connection, pool: schema.Pool) -> Result[Unit, NetError] {
  var calls: Map[Int, Call] = {}
  while true {
    match conn.next_event(timeout: 60s) {
      Ok(.Request({id, path, headers, end, ..})) => {
        conn.respond(id, 200, headers: rpc.response_headers())
        let call = Call(path:, headers:, state: rpc.inbound(), messages: [])
        if end { answer(conn, pool, id, call) } else { calls[id] = call }
      }
      Ok(.Data({id, data, end})) => if let Ok(call) = calls.get(id) {
        match rpc.receive(call.state, data, LIMIT) {
          Ok(next) => {
            let grown = {...call, state: next.inbound, messages: call.messages + next.messages}
            calls[id] = grown
            if end {
              calls = calls.remove(id)
              answer(conn, pool, id, grown)
            }
          }
          Err(problem) => {
            calls = calls.remove(id)
            conn.send_trailers(id, rpc.status_trailers(rpc.status_of_frame(problem, call.headers)))
          }
        }
      }
      Ok(.Reset({id, ..})) => calls = calls.remove(id)
      Ok(.Closed(_)) => return
      Err(problem) => return Err(problem)
      else => {}
    }
  }
}

cli main(set: Path) [fs, net, time, error, io] {
  let pool = schema.load(set.read_bytes()?)?
  let listener = net.listen("127.0.0.1", 0)?
  print ${listener.port}
  io.flush_stdout()
  while true {
    let sock = listener.accept(timeout: 60s)?
    # One client that goes away does not end the service.
    if let Err(problem) = serve(sock.http2_server()?, pool) { eprint $problem.message }
  }
}
