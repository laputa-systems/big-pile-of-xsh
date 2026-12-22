##! Bounded outgoing queue for one peer. Pure: the server owns the sockets.
#
# Bytes wait in order in a short list of blocks. XSH walks every nested element
# when a record that holds a list is copied and changed, so a long list would
# make each push cost time proportional to the queue. Neighbouring blocks are
# therefore merged as the queue grows: 64 MiB of small frames is a few dozen
# blocks, and each byte is copied about once for each doubling.

## Small frames collect in the tail up to this size.
export const SMALL_BLOCK = 16384

## Blocks are not merged beyond this size.
export const LARGE_BLOCK = 4194304

## Most bytes offered to the host in one send.
export const CHUNK = 262144

## Joined frames. `frames` is how many deliveries it completes when sent.
export type Block = {data: Bytes, frames: Int}

## One peer's queue: `blocks` in order, then `tail`, which collects small
## frames. `bytes` is exact. `frames` counts the deliveries of the tail and of
## every block that is not fully sent. `blocked` is set while the host refuses
## more bytes, and `progress_at` is when bytes last moved or began to wait.
export type Outbox = {
  blocks: List[Block],
  tail: Bytes,
  tail_frames: Int,
  bytes: Int,
  frames: Int,
  blocked: Bool,
  progress_at: Int,
}

## What one peer may have waiting before the broker drops it.
export type Limits = {bytes: Int, frames: Int, stall_ns: Int}

## An empty queue.
export pure empty() -> Outbox {
  Outbox(blocks: [], tail: b"", tail_frames: 0, bytes: 0, frames: 0, blocked: false, progress_at: 0)
}

## Ends the tail and merges from the end while the block before is not much
## larger. That leaves sizes that at least halve from one block to the next,
## apart from full ones.
export pure seal(box: Outbox) -> Outbox {
  return box when box.tail.is_empty()
  var blocks = box.blocks
  var last = Block(box.tail, box.tail_frames)
  while ! blocks.is_empty() {
    let before = blocks[-1]
    break when before.data.len() >= 2 * last.data.len() or before.data.len() + last.data.len() > LARGE_BLOCK
    last = Block(bytes.concat([before.data, last.data]), before.frames + last.frames)
    blocks = blocks[..blocks.len() - 1]
  }

  {...box, blocks: blocks + [last], tail: b"", tail_frames: 0}
}

## Appends one frame. `deliveries` is 1 for a MSG and 0 for protocol replies.
export pure push(box: Outbox, frame: Bytes, deliveries: Int, now: Int) -> Outbox {
  let base = if box.tail.len() + frame.len() > SMALL_BLOCK { seal(box) } else { box }
  Outbox(
    blocks: base.blocks,
    tail: if base.tail.is_empty() {
      frame
    } else {
      bytes.concat([base.tail, frame])
    },
    tail_frames: base.tail_frames + deliveries,
    bytes: base.bytes + frame.len(),
    frames: base.frames + deliveries,
    blocked: base.blocked,
    progress_at: if base.bytes == 0 {
      now
    } else {
      base.progress_at
    },
  )
}

## The next bytes to offer to the host; empty when nothing waits. The queue
## has to be sealed.
export pure head(box: Outbox) -> Bytes {
  return b"" when box.blocks.is_empty()
  let data = box.blocks[0].data
  if data.len() > CHUNK { data[..CHUNK] } else { data }
}

## Removes exactly the `sent` bytes that the host accepted from `head(box)`.
export pure advance(box: Outbox, sent: Int, now: Int) -> Outbox {
  return box when sent <= 0
  let first = box.blocks[0]
  let part = sent < first.data.len()
  let left: List[Block] = if part { [Block(first.data[sent..], first.frames)] } else { [] }
  {
    ...box,
    blocks: left + box.blocks[1..],
    bytes: box.bytes - sent,
    frames: if part { box.frames } else { box.frames - first.frames },
    progress_at: now,
  }
}

## Whether the queue holds more than its limits allow.
export pure over(box: Outbox, limits: Limits) -> Bool {
  box.bytes > limits.bytes or box.frames > limits.frames
}

## Whether bytes have waited for the whole stall limit and none moved.
export pure stalled(box: Outbox, limits: Limits, now: Int) -> Bool {
  box.bytes > 0 and now - box.progress_at >= limits.stall_ns
}

## Bytes accepted by a `send` of `length` bytes that ran out of time, read from
## its message, or null when the message does not say so exactly.
#
# `NetError.Timeout` has no field for this and the wording is not documented,
# so every part of it is checked. On null the caller must close the
# connection: an unknown prefix can be neither resent nor skipped.
export pure sent_prefix(message: Str, length: Int) -> Int? {
  let words = message.split(" ")
  return null when words.len() != 6
  return null when words[0] != "send:" or words[1] != "sent" or words[3] != "of" or words[5] != "bytes"
  let sent = words[2].parse_int_decimal() ?? -1
  let total = words[4].parse_int_decimal() ?? -1
  return null when total != length or sent < 0 or sent >= length
  sent
}
