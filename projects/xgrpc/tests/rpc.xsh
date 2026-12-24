##! gRPC calls: messages out of pieces, statuses, and a client and a server of this lane
##! against each other. `dev/oracle xgrpc` runs both against gRPC for Go.

use bytes
use process
use xgrpc.frame
use xgrpc.rpc

test messages_arrive_in_any_pieces {
  let wanted = [b"", b"a", b"x".repeat(300)?, b"end"]
  let body = bytes.concat([frame.encode_message(message, 1000)? for message in wanted])
  for size in [1, 2, 4, 5, 6, 7, 299, 306, 1000] {
    var state = rpc.inbound()
    let got: List[Bytes] = collect {
      for piece in range((body.len() + size - 1) / size) {
        let next = rpc.receive(state, body[piece * size..(piece + 1) * size], 1000)?
        state = next.inbound
        yield @next.messages
      }
    }

    assert got == wanted and rpc.is_whole(state), f"pieces of {size}"
  }

  let cut = rpc.receive(rpc.inbound(), body.slice(0, body.len() - 1), 1000)?
  assert cut.messages.len() == 3 and ! rpc.is_whole(cut.inbound)
}

test a_message_over_the_limit_is_refused_from_its_length {
  let head = b"\0\0\0\x03\xe9"
  assert rpc.receive(rpc.inbound(), head, 1000) is Err(.MessageTooLarge {limit: 1000})
  assert rpc.receive(rpc.inbound(), b"\x01\0\0\0\0", 1000) is Err(.CompressedFlag)
}

test a_status_survives_its_trailers {
  for message in ["", "plain", "100% gone, naïve", "line\nbreak"] {
    let status = rpc.RpcStatus(5, message)
    assert rpc.status_of(rpc.status_trailers(status, [rpc.entry("x", "1")]), 200) == status
  }

  assert rpc.status_trailers(rpc.RpcStatus(0, "")) == [rpc.entry("grpc-status", "0")]
}

test an_answer_without_a_status_gets_one {
  for case in [{http: 401, code: 16}, {http: 404, code: 12}, {http: 503, code: 14}, {http: 200, code: 2}] {
    assert rpc.status_of([], case.http).code == case.code
  }

  assert rpc.status_of([rpc.entry("grpc-status", "none")], 200).code == 2
  assert [rpc.status_of_reset(code).code for code in [7, 8, 11, 12, 2]] == [14, 1, 8, 7, 13]
}

test a_deadline_fits_its_header {
  for case in [{limit: 100, text: "100m"}, {limit: 99999999, text: "99999999m"}, {limit: 100000000, text: "100000S"}] {
    assert rpc.header(rpc.request_headers([], timeout_ms: case.limit), "grpc-timeout") == case.text
  }
}

test every_kind_of_call_over_cleartext { |ctx|
  let xsh = f"{ctx.xsh_bin}"
  let fixtures = ctx.core_dir / p"fixtures"
  let serve = process.command_argv(ctx.xsh_bin, [xsh, f"{fixtures}/rpc_server.xsh"])
  let server = process.spawn_duplex(serve, lifetime: 60s)?
  let port = (server.read_stdout_line(64, timeout: 10s)? ?? b"").utf8()?.trim()
  let check = process.command_argv(ctx.xsh_bin, [xsh, f"{fixtures}/rpc_client.xsh", port])
  let peer = process.spawn_duplex(check, lifetime: 60s)?
  assert (peer.read_stdout_line(64, timeout: 50s)? ?? b"").utf8()?.trim() == "ok"
  let _ = server.cancel()
}
