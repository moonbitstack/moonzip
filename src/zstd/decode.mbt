///|
/// A compressed block: literals first, then the sequences that place them.
fn decode_block(
  frame : Frame,
  block : BytesView,
) -> Unit raise @moonzip.Refused {
  let (literals, used) = read_literals(frame, block)
  let mut at = used
  if at >= block.length() {
    // A block with no sequences section at all: everything is literals.
    for b in literals {
      frame.out.push(b)
    }
    return
  }
  let first = block[at].to_int()
  let mut count = 0
  if first < 128 {
    count = first
    at += 1
  } else if first < 255 {
    if at + 1 >= block.length() {
      raise @moonzip.Truncated(at~)
    }
    count = ((first - 128) << 8) + block[at + 1].to_int()
    at += 2
  } else {
    if at + 2 >= block.length() {
      raise @moonzip.Truncated(at~)
    }
    count = block[at + 1].to_int() + (block[at + 2].to_int() << 8) + 0x7F00
    at += 3
  }
  if count == 0 {
    for b in literals {
      frame.out.push(b)
    }
    return
  }
  if at >= block.length() {
    raise @moonzip.Truncated(at~)
  }
  let modes = block[at].to_int()
  at += 1
  if (modes & 0x03) != 0 {
    raise @moonzip.Header(
      at=at - 1,
      what="a sequence header with reserved bits set",
    )
  }
  let ll_mode = (modes >> 6) & 3
  let of_mode = (modes >> 4) & 3
  let ml_mode = (modes >> 2) & 3
  let ll_made = read_table(frame.ll_table, ll_mode, block, at, 9, PredefinedLl)
  frame.ll_table = Some(ll_made.0)
  at = ll_made.1
  let of_made = read_table(frame.of_table, of_mode, block, at, 8, PredefinedOf)
  frame.of_table = Some(of_made.0)
  at = of_made.1
  let ml_made = read_table(frame.ml_table, ml_mode, block, at, 9, PredefinedMl)
  frame.ml_table = Some(ml_made.0)
  at = ml_made.1
  let ll = match frame.ll_table {
    Some(t) => t
    None =>
      raise @moonzip.Header(
        at~,
        what="a sequence with no literals-length table",
      )
  }
  let of_ = match frame.of_table {
    Some(t) => t
    None => raise @moonzip.Header(at~, what="a sequence with no offset table")
  }
  let ml = match frame.ml_table {
    Some(t) => t
    None =>
      raise @moonzip.Header(at~, what="a sequence with no match-length table")
  }
  let bits = Rev::new(block[at:])
  let mut ll_state = ll.initial(bits)
  let mut of_state = of_.initial(bits)
  let mut ml_state = ml.initial(bits)
  let mut literals_at = 0
  for index in 0..<count {
    let offset_code = of_.symbol(of_state)
    let offset_value = (1 << offset_code) + bits.take(offset_code)
    let match_code = ml.symbol(ml_state)
    let match_length = if match_code < 32 {
      match_code + 3
    } else {
      match_base[match_code - 32] + bits.take(match_extra[match_code - 32])
    }
    let lit_code = ll.symbol(ll_state)
    let lit_length = if lit_code < 16 {
      lit_code
    } else {
      literals_base[lit_code - 16] + bits.take(literals_extra[lit_code - 16])
    }
    // The literals for this sequence, then the match it points at.
    if literals_at + lit_length > literals.length() {
      raise @moonzip.Header(
        at~,
        what="a sequence that wants more literals than the block has",
      )
    }
    for k in 0..<lit_length {
      frame.out.push(literals[literals_at + k])
    }
    literals_at += lit_length
    let distance = resolve_offset(frame.repeats, offset_value, lit_length)
    if distance <= 0 || distance > frame.out.length() {
      raise @moonzip.Distance(at=frame.out.length())
    }
    if distance > frame.window {
      raise @moonzip.Distance(at=frame.out.length())
    }
    let from = frame.out.length() - distance
    for k in 0..<match_length {
      // Byte at a time, because a match may overlap itself: the copy is what
      // makes "aaaa" compress to a length and a distance.
      let byte = frame.out[from + k]
      frame.out.push(byte)
    }
    if index + 1 < count {
      ll_state = ll.step(ll_state, bits)
      ml_state = ml.step(ml_state, bits)
      of_state = of_.step(of_state, bits)
    }
  }
  // Whatever literals are left over end the block.
  while literals_at < literals.length() {
    frame.out.push(literals[literals_at])
    literals_at += 1
  }
}

///|
/// Which repeat offset a sequence means, and the new history after it.
///
/// A literals length of zero shifts the meaning of the three small offset values
/// by one, so that "the previous distance" and "the one before that" stay
/// reachable when there are no literals in between — which is how a run of
/// matches at rotating distances is encoded.
fn resolve_offset(
  repeats : Array[Int32],
  offset_value : Int32,
  literals : Int32,
) -> Int32 {
  if offset_value > 3 {
    let distance = offset_value - 3
    repeats[2] = repeats[1]
    repeats[1] = repeats[0]
    repeats[0] = distance
    return distance
  }
  if literals > 0 {
    let index = offset_value - 1
    let distance = repeats[index]
    // Move the used one to the front, shifting the ones before it back.
    let mut k = index
    while k > 0 {
      repeats[k] = repeats[k - 1]
      k -= 1
    }
    repeats[0] = distance
    return distance
  }
  if offset_value == 3 {
    // The special case: "repeat1 minus one", for a run whose distance shrank by
    // one byte at the block boundary.
    let distance = repeats[0] - 1
    if distance <= 0 {
      return -1
    }
    repeats[2] = repeats[1]
    repeats[1] = repeats[0]
    repeats[0] = distance
    return distance
  }
  let index = offset_value
  let distance = repeats[index]
  let mut k = index
  while k > 0 {
    repeats[k] = repeats[k - 1]
    k -= 1
  }
  repeats[0] = distance
  distance
}

///|
/// Which of the three predefined tables a mode means when it asks for one.
priv enum Predefined {
  PredefinedLl
  PredefinedOf
  PredefinedMl
}

///|
/// A table from a compression mode: stated, one symbol, described, or repeated.
fn read_table(
  previous : Table?,
  mode : Int32,
  block : BytesView,
  at : Int32,
  max_log : Int32,
  which : Predefined,
) -> (Table, Int32) raise @moonzip.Refused {
  match mode {
    0 =>
      (
        match which {
          PredefinedLl => predefined_literals_length()
          PredefinedOf => predefined_offset()
          PredefinedMl => predefined_match_length()
        },
        at,
      )
    1 => {
      if at >= block.length() {
        raise @moonzip.Truncated(at~)
      }
      let symbol = block[at].to_int()
      (Table::single(symbol, 6), at + 1)
    }
    2 => {
      if at >= block.length() {
        raise @moonzip.Truncated(at~)
      }
      let (dist, used) = Dist::read(block[at:])
      if dist.log > max_log {
        raise @moonzip.Header(
          at~,
          what="a probability table scaled past its limit",
        )
      }
      (Table::build(dist), at + used)
    }
    _ =>
      match previous {
        Some(table) => (table, at)
        None =>
          raise @moonzip.Header(
            at~,
            what="a repeat of a table that has not been sent yet",
          )
      }
  }
}
