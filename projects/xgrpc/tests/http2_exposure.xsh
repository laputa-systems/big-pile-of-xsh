##! `net.parse_request_head` reads HTTP/1.1. The client preface (RFC 9113
##! section 3.5) and a binary frame header are malformed input to it, so a server
##! that takes both protocols can tell them apart. HTTP/2 itself is behind
##! `TcpConnection.http2_server`.

use bytes
use net
use xgrpc.frame

test http2_client_preface_is_rejected_by_net_request_head_parser {
  let preface = bytes.from_text("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")?
  assert preface.hex() == "505249202a20485454502f322e300d0a0d0a534d0d0a0d0a"
  assert preface.len() == 24
  let result = net.parse_request_head(preface)
  assert result is Err(.MalformedHead {..})
  test.error_kind(result, "net-malformed-head")
}

test http2_binary_frame_is_rejected_by_net_request_head_parser {
  let header = frame.encode_frame_header(0, 4, 0, 0)?
  assert header.hex() == "000000040000000000"
  let result = net.parse_request_head(header)
  assert result is Err(.MalformedHead {..})
  test.error_kind(result, "net-malformed-head")
}

test http1_grpc_shaped_head_is_accepted {
  let request = bytes.from_text("POST /x HTTP/1.1\r\ncontent-type: application/grpc\r\nte: trailers\r\n\r\n")?
  guard let head = net.parse_request_head(request)? else {
    fail "the HTTP/1.1 head is complete"
  }
  assert head.method == "POST"
  assert head.target == "/x"
  assert head.version == "HTTP/1.1"
  assert head.consumed == request.len()
}
