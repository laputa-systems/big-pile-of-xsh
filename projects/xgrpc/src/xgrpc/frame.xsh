##! gRPC length-prefixed message framing and HTTP/2 frame header helpers.

use bytes
use xgrpc.wire

## Why a gRPC frame could not be read.
export error FrameError = CompressedFlag | MessageTooLarge(limit: Int) | BadFrameLength | Wire(error: wire.WireError)

## One gRPC message frame: 1 compression flag byte + 4-byte big-endian length.
export pure encode_message(payload: Bytes, max_length: Int) -> Result[Bytes, FrameError] {
  if payload.len() > max_length { return Err(.MessageTooLarge(limit: max_length)) }
  let length = bytes.pack_be(payload.len(), 4)
  match length {
    Ok(prefix) => {
      let flag = bytes.from_ints([0])
      match flag {
        Ok(b) => Ok(bytes.concat([b, prefix, payload]))
        else => Err(.BadFrameLength())
      }
    }
    else => Err(.BadFrameLength())
  }
}

## Decode one gRPC message frame from `data`. Returns the payload and
## bytes consumed, or null when the frame is incomplete.
export type DecodedMessage = {payload: Bytes, size: Int}

## Decode one gRPC message frame from `data`. Returns the payload and
## bytes consumed, or an error when the frame is incomplete.
export pure decode_message(data: Bytes) -> Result[DecodedMessage, FrameError] {
  if data.len() < 5 { return Err(.BadFrameLength()) }
  return Err(.CompressedFlag()) when data.byte_at(0) != 0
  let length = bytes.unpack_be(data.slice(1, 4), 4)
  match length {
    Ok(n) => {
      if n > data.len() - 5 { return Err(.MessageTooLarge(limit: data.len())) }
      Ok(DecodedMessage(payload: data.slice(5, n), size: 5 + n))
    }
    else => Err(.BadFrameLength())
  }
}

## Decode every complete gRPC frame in `data`, stopping at a partial tail.
export pure decode_all_messages(data: Bytes) -> Result[List[Bytes], FrameError] {
  var messages: List[Bytes] = []
  var offset = 0
  while data.len() - offset >= 5 {
    let next = decode_message(data.slice(offset, data.len() - offset))?
    messages += [next.payload]
    offset += next.size
  }

  Ok(messages)
}

## One HTTP/2 frame header: 24-bit length, 8-bit type, 8-bit flags, 31-bit id.
export type Http2Header = {length: Int, type: Int, flags: Int, stream_id: Int}

## Encode an HTTP/2 frame header (9 bytes).
export pure encode_frame_header(length: Int, frame_type: Int, flags: Int, stream_id: Int) -> Result[Bytes, FrameError] {
  return Err(.BadFrameLength()) when length < 0 or length > 16777215 or frame_type < 0 or frame_type > 255 or flags < 0 or flags > 255 or stream_id < 0 or stream_id > 2147483647
  let length_bytes = bytes.from_ints([length / 65536, length / 256 % 256, length % 256])
  let middle = bytes.from_ints([frame_type, flags])
  let id_bytes = bytes.pack_be(stream_id, 4)
  match length_bytes {
    Ok(first) => {
      match middle {
        Ok(second) => {
          match id_bytes {
            Ok(third) => Ok(bytes.concat([first, second, third]))
            else => Err(.BadFrameLength())
          }
        }
        else => Err(.BadFrameLength())
      }
    }
    else => Err(.BadFrameLength())
  }
}

## Decode an HTTP/2 frame header from the first 9 bytes.
export pure decode_frame_header(data: Bytes) -> Result[Http2Header, FrameError] {
  if data.len() < 9 { return Err(.BadFrameLength()) }
  let length = Ok((data.byte_at(0) ?? 0) * 65536 + (data.byte_at(1) ?? 0) * 256 + (data.byte_at(2) ?? 0))
  let type_flags = bytes.unpack_be(data.slice(3, 2), 2)
  let stream_id = bytes.unpack_be(data.slice(5, 4), 4)
  match length {
    Ok(n) => {
      match type_flags {
        Ok(tf) => {
          match stream_id {
            Ok(id) => Ok(Http2Header(length: n, type: tf / 256, flags: tf % 256, stream_id: id % 2147483648))
            else => Err(.BadFrameLength())
          }
        }
        else => Err(.BadFrameLength())
      }
    }
    else => Err(.BadFrameLength())
  }
}
