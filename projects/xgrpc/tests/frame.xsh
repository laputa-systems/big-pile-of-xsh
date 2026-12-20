##! gRPC message framing and HTTP/2 frame headers.

use bytes
use xgrpc.frame
use xgrpc.message
use xgrpc.wire

test grpc_message_framing_roundtrip {
  let payload = bytes.from_ints([8, 172, 2])?
  let framed = frame.encode_message(payload, 4096)?
  assert framed.hex() == "000000000308ac02"
  let decoded = frame.decode_message(framed)?
  assert decoded.payload.hex() == payload.hex() and decoded.size == 8
}

test grpc_message_framing_rejects_compressed_and_oversized {
  assert frame.encode_message(bytes.from_ints([1, 2, 3])?, 2) is Err(_)
  let compressed = bytes.from_ints([1, 0, 0, 0, 2, 8, 1])?
  assert frame.decode_message(compressed) is Err(_)
  let short = bytes.from_ints([0, 0, 0, 0, 10, 8])?
  assert frame.decode_message(short) is Err(_)
}

test grpc_decode_all_messages_stops_at_partial_tail {
  let first = frame.encode_message(bytes.from_ints([8, 1])?, 100)?
  let second = frame.encode_message(bytes.from_ints([8, 2])?, 100)?
  let combined = bytes.concat([first, second, bytes.from_ints([0, 0])?])
  let messages = frame.decode_all_messages(combined)?
  assert messages.len() == 2
  assert messages[0].hex() == "0801" and messages[1].hex() == "0802"
}

test http2_frame_header_roundtrip {
  let header = frame.encode_frame_header(16384, 0, 4, 1)?
  assert header.hex() == "004000000400000001"
  let decoded = frame.decode_frame_header(header)?
  assert decoded.length == 16384 and decoded.type == 0 and decoded.flags == 4 and decoded.stream_id == 1
  let data = frame.encode_frame_header(0, 1, 0, 3)?
  assert frame.decode_frame_header(data)?.type == 1
}

test http2_frame_header_rejects_bad_values {
  assert frame.encode_frame_header(-1, 0, 0, 1) is Err(_)
  assert frame.encode_frame_header(16777216, 0, 0, 1) is Err(_)
  assert frame.encode_frame_header(0, 256, 0, 1) is Err(_)
  assert frame.decode_frame_header(bytes.from_ints([0, 0, 0])?) is Err(_)
}

test framed_message_carries_decodable_payload {
  let schema = message.Schema(name: "Demo", fields: [message.FieldDesc(number: 1, name: "id", kind: message.Int32)])
  let encoded = message.encode(schema, [message.Entry(field: schema.fields[0], value: message.Number(300))])?
  let framed = frame.encode_message(encoded, 4096)?
  let decoded = frame.decode_message(framed)?
  let value = message.decode(schema, decoded.payload)?
  assert value.values[0].value == message.Number(300)
}
