##! L0 probe and regression cases for current XSH HTTP/2 exposure.
##
## The only server-side HTTP request parser exposed by `net` is
## `net.parse_request_head`, which documents HTTP/1.1 input. These fixed,
## local probes show that the HTTP/2 client connection preface (RFC 9113
## section 3.5) and a binary HTTP/2 frame header are rejected as malformed,
## while an HTTP/1.1 gRPC-shaped head still parses. When a generic HTTP/2
## transport is exposed, update this probe and PARITY.md/FEEDBACK.md F-01.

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
  match result {
    Err(.MalformedHead {message, ..}) => assert message == "invalid HTTP version"
    Ok(_) => fail "an HTTP/2 preface must not parse as an HTTP/1.1 head"
    Err(_) => fail "expected MalformedHead for the HTTP/2 preface"
  }
}

test http2_binary_frame_is_rejected_by_net_request_head_parser {
  let header = frame.encode_frame_header(0, 4, 0, 0)?
  assert header.hex() == "000000040000000000"
  let result = net.parse_request_head(header)
  assert result is Err(.MalformedHead {..})
  test.error_kind(result, "net-malformed-head")
  match result {
    Err(.MalformedHead {message, ..}) => assert message == "invalid token"
    Ok(_) => fail "a binary HTTP/2 SETTINGS header must not parse as an HTTP/1.1 head"
    Err(_) => fail "expected MalformedHead for the HTTP/2 frame header"
  }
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
