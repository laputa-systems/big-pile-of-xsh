##! Cost of one eight-byte access to interpreter memory on its own, without the
##! instruction loop around it. Modes: loop (nothing), method (one word method),
##! store, load (aligned), store-across, load-across (three bytes off alignment),
##! bytes-load (the same aligned load from an immutable Bytes).
##! Usage: xsh fixtures/memory_cells.xsh MODE COUNT

pure work(mode: Str, count: Int) -> Result[Int] {
  let zero = [0 for _ in range(64)]
  let image = b"\x01\x02\x03\x04\x05\x06\x07\x08".repeat(2048)?
  var chunks: Map[Int, List[Int]] = {i: zero for i in range(32)}
  let skew = if mode.ends_with("across") { 3 } else { 0 }
  var total = 0
  for i in range(count) {
    let addr = i * 8 % 8192 + skew
    if mode == "method" {
      total = total.word_xor(addr)
    } else if mode.starts_with("store") {
      let shift = addr % 8 * 8
      let chunk = addr / 512
      let cell = addr % 512 / 8
      if chunk not in chunks { chunks[chunk] = zero }
      let kept = -1.word_shl(shift).word_xor(-1)
      chunks[chunk][cell] = chunks[chunk][cell].word_and(kept).word_or(i.word_shl(shift))
      if shift > 0 {
        let next = addr + 8
        let next_chunk = next / 512
        let next_cell = next % 512 / 8
        if next_chunk not in chunks { chunks[next_chunk] = zero }
        let high = 1.word_shl(shift) - 1
        chunks[next_chunk][next_cell] = chunks[next_chunk][next_cell].word_and(high.word_xor(-1))
          .word_or(i.word_shr(64 - shift))
      }
    } else if mode.starts_with("load") {
      let shift = addr % 8 * 8
      let chunk = addr / 512
      var word = if chunk in chunks { chunks[chunk][addr % 512 / 8].word_shr(shift) } else { 0 }
      if shift > 0 {
        let next = addr + 8
        let next_chunk = next / 512
        if next_chunk in chunks {
          word = word.word_or(chunks[next_chunk][next % 512 / 8].word_shl(64 - shift))
        }
      }

      total = total.word_xor(word)
    } else if mode == "bytes-load" {
      total = total.word_xor(bytes.unpack_le(image.slice(addr, 8), 8)?)
    }
  }

  Ok(total + chunks.len())
}

cli main(mode: Str, count: Int) [error, io] {
  print f"{work(mode, count)?}"
}
