///|
fn Dec::compressed(self : Dec) -> Unit raise @moonzip.Refused {
  let bits = self.bits
  let frame = Frame::new()
  for kind in 0..<3 {
    let count = read_count(bits) + 1
    frame.blocks[kind] = count
    if count >= 2 {
      frame.types.push(read_prefix(bits, count + 2, count + 2))
      frame.sizes.push(read_prefix(bits, 26, 26))
      let code = frame.sizes[kind].read(bits)
      frame.length[kind] = block_len_offset[code] +
        bits.take(block_len_bits[code])
    } else {
      // A stream with one block type still indexes these two per stream, so the
      // slots have to exist even though nothing reaches them.
      frame.types.push(Code::one(0))
      frame.sizes.push(Code::one(0))
    }
  }
  let shared = bits.take(6)
  let npostfix = shared & 3
  let ndirect = shared >> 2 << npostfix
  let alphabet = 16 + ndirect + (48 << npostfix)
  frame.distance_codes = distances(npostfix, ndirect, alphabet)
  let literal_blocks = frame.blocks[0]
  frame.modes = FixedArray::make(literal_blocks, 0)
  for i in 0..<literal_blocks {
    frame.modes[i] = bits.take(2)
  }
  let (literal_trees, map) = read_context_map(bits, literal_blocks << 6)
  frame.context = map
  frame.flat = FixedArray::make(literal_blocks, false)
  for block in 0..<literal_blocks {
    let base = block << 6
    let mut flat = true
    for c in 1..<64 {
      if map[base + c] != map[base] {
        flat = false
        break
      }
    }
    frame.flat[block] = flat
  }
  let (distance_trees, dmap) = read_context_map(bits, frame.blocks[2] << 2)
  frame.distance_context = dmap
  for _ in 0..<literal_trees {
    frame.literals.push(read_prefix(bits, 256, 256))
  }
  for _ in 0..<frame.blocks[1] {
    frame.commands.push(read_prefix(bits, 704, 704))
  }
  for _ in 0..<distance_trees {
    frame.distances.push(read_prefix(bits, alphabet, alphabet))
  }
  self.commands(frame)
  if self.remaining < 0 {
    raise @moonzip.Header(
      at=bits.at(),
      what="a meta-block that produced too much",
    )
  }
}

///|
/// The command loop: the whole body of a compressed meta-block.
///
/// Each command inserts some literals and then copies some bytes from earlier in
/// the output, possibly reaching into the static dictionary instead. The loop ends
/// when the meta-block's length is used up — the last command's copy is never
/// performed, which is how a stream whose tail is all literals says so.
fn Dec::commands(self : Dec, frame : Frame) -> Unit raise @moonzip.Refused {
  let bits = self.bits
  while self.remaining > 0 {
    if frame.length[1] == 0 {
      frame.switch_block(1, bits)
    }
    let cmd = cmd_lut[frame.commands[frame.recent[3]].read(bits)]
    let mut insert = cmd.insert + bits.take(cmd.insert_bits)
    let copy = cmd.copy + bits.take(cmd.copy_bits)
    frame.length[1] -= 1
    self.remaining -= insert
    while insert > 0 {
      if frame.length[0] == 0 {
        frame.switch_block(0, bits)
      }
      let block = frame.recent[1]
      let literal = if frame.flat[block] {
        frame.literals[frame.context[block << 6]].read(bits)
      } else {
        let size = self.out.length()
        let previous = if size > 0 { self.out[size - 1].to_int() } else { 0 }
        let before = if size > 1 { self.out[size - 2].to_int() } else { 0 }
        let slot = context_id(frame.modes[block], previous, before)
        frame.literals[frame.context[(block << 6) + slot]].read(bits)
      }
      frame.length[0] -= 1
      self.push(literal.to_byte())
      insert -= 1
    }
    if self.remaining <= 0 {
      return
    }
    let mut distance = 0
    let mut rewind = 0
    if cmd.distance >= 0 {
      self.last -= 1
      distance = self.recent[self.last & 3]
      rewind = if cmd.distance == 0 { 1 } else { 0 }
    } else {
      if frame.length[2] == 0 {
        frame.switch_block(2, bits)
      }
      let slot = (frame.recent[5] << 2) + cmd.context
      let symbol = frame.distances[frame.distance_context[slot]].read(bits)
      frame.length[2] -= 1
      if symbol < 16 {
        distance = self.short_distance(symbol)
        rewind = if symbol == 0 { 1 } else { 0 }
      } else {
        let codes = frame.distance_codes
        distance = codes.offset[symbol] +
          (bits.take(codes.extra[symbol]) << codes.npostfix)
      }
    }
    self.copy(distance, copy, rewind)
  }
}

///|
/// The sixteen short distance codes: the last distance, the one before it, and
/// offsets of -3..3 and -3..3 around those.
///
/// Six nibbles packed into one constant, three bits of sign each.
fn Dec::short_distance(self : Dec, symbol : Int32) -> Int32 {
  if symbol <= 3 {
    let distance = self.recent[(self.last - (symbol - 3)) & 3]
    if symbol == 0 {
      self.last -= 1
    }
    return distance
  }
  let mut index = 3
  let mut base = symbol - 10
  if symbol < 10 {
    base = symbol - 4
  } else {
    index = 2
  }
  let distance = self.recent[(self.last + index) & 3] +
    ((0x605142 >> (4 * base)) & 0xF) -
    3
  if distance <= 0 {
    0x7FFFFFFF
  } else {
    distance
  }
}

///|
/// A back-reference, or a dictionary word when the distance reaches past the
/// start of the window.
///
/// `rewind` is how much of a distance-ring roll the command undid to say "the
/// last distance": a real copy puts it back, a dictionary reference keeps it
/// undone, because a dictionary word is not a distance the ring should remember.
fn Dec::copy(
  self : Dec,
  distance : Int32,
  length : Int32,
  rewind : Int32,
) -> Unit raise @moonzip.Refused {
  let size = self.out.length()
  let reach = if size < self.max_backward { size } else { self.max_backward }
  if distance > reach {
    if distance > 0x7FFFFFFC {
      raise @moonzip.Distance(at=size)
    }
    if size + length + 32 > self.limit {
      raise @moonzip.Exceeded(limit=self.limit)
    }
    dictionary_word(distance, reach, length, self.out)
    self.last += rewind
    self.remaining -= self.out.length() - size
    return
  }
  if distance <= 0 {
    raise @moonzip.Distance(at=size)
  }
  self.recent[self.last & 3] = distance
  self.last += 1
  for _ in 0..<length {
    let byte = self.out[self.out.length() - distance]
    self.push(byte)
  }
  self.remaining -= length
}
