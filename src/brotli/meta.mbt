///|
/// One meta-block, from a parse that has already been decided.
///
/// The separation is what makes the optimal search affordable to be wrong: the
/// search proposes parses and this writes each of them to a throwaway writer, so
/// the one that goes into the stream is the one that actually came out smallest.
/// A price model cannot see the code descriptions — the trees themselves are a
/// kilobyte on a block of this size — and a search that trusts its own arithmetic
/// over the encoder's output is a search that can lose to the parse it started
/// from.
fn encode_block(
  w : BitWriter,
  data : BytesView,
  at : Int32,
  span : Int32,
  reach : Int32,
  steps : Array[Step],
  mode : Int32,
  split : Bool,
  contexts : Bool,
  insert_offsets : FixedArray[Int32],
  copy_offsets : FixedArray[Int32],
  distance_codes : Distances,
) -> Unit {
  // How much of the block is a trailing literal run, which is its own command.
  let mut tail = span
  for step in steps {
    tail -= step.insert + step.taken
  }
  // The command stream, in order. It is built before the histograms because the
  // split search walks it twice: once to find where the cut pays, and once to
  // count each half.
  let total_cmds = steps.length() + (if tail > 0 { 1 } else { 0 })
  let codes = FixedArray::make(if total_cmds > 0 { total_cmds } else { 1 }, 0)
  let literals = FixedArray::make(256, 0)
  // Literals counted per context: which of the 64 sub-alphabets each one falls in,
  // decided by the two bytes before it. Only filled when the block models them.
  let ctx_hist = FixedArray::make(if contexts { 64 * 256 } else { 256 }, 0)
  // Where each literal sits in the input, in the order they are emitted. The
  // literal stream can be cut into two block types like the command stream, and
  // that cut falls between two of these.
  let lit_pos : Array[Int32] = []
  let offsets = FixedArray::make(64, 0)
  // The ring of recent distances, starting from the four the format starts with
  // so that the first copy of a stream can also be a short code.
  let ring = FixedArray::make(4, 0)
  ring[0] = 16
  ring[1] = 15
  ring[2] = 11
  ring[3] = 4
  let mut last = 0
  let mut cursor = at
  let mut index = 0
  for step in steps {
    let (insert_code, _) = length_code(insert_offsets, step.insert)
    let (copy_code, _) = length_code(copy_offsets, step.copy)
    let distance = step_distance(step, cursor + step.insert, reach)
    let mut dcode = short_distance_code(distance, ring, last)
    if dcode < 0 {
      let (code, _, _) = distance_codes.code(distance)
      dcode = code
    }
    // `dcode` of zero is "the distance before", and the command alphabet has a
    // spelling of its own for that: the decoder takes the distance from its ring
    // and reads nothing from the distance alphabet. Using it is worth more than a
    // short code, because a short code still has to be *named* in the distance
    // tree — a symbol that is nearly free but not free.
    let implicit = if dcode == 0 {
      implicit_command_code(insert_code, copy_code)
    } else {
      -1
    }
    codes[index] = if implicit >= 0 {
      implicit
    } else {
      command_code(insert_code, copy_code)
    }
    if implicit < 0 {
      offsets[dcode] += 1
    }
    last = remember_distance(distance, dcode, step.dict >= 0, ring, last)
    for i in 0..<step.insert {
      let byte = data[cursor + i].to_int()
      literals[byte] += 1
      if contexts {
        ctx_hist[literal_context(data, cursor + i, mode) * 256 + byte] += 1
        lit_pos.push(cursor + i)
      }
    }
    cursor += step.insert + step.taken
    index += 1
  }
  for i in 0..<tail {
    let byte = data[cursor + i].to_int()
    literals[byte] += 1
    if contexts {
      ctx_hist[literal_context(data, cursor + i, mode) * 256 + byte] += 1
      lit_pos.push(cursor + i)
    }
  }
  // The tail command is part of the stream like any other, so it has to be in
  // the histogram of whichever half it falls in. Leaving it out produced a stream
  // whose command tree held a single symbol that was not the one the tail used —
  // a bug that only appears when a block ends on a literal run, which is to say
  // every small input.
  if tail > 0 {
    let (insert_code, _) = length_code(insert_offsets, tail)
    let (copy_code, _) = length_code(copy_offsets, 2)
    codes[index] = command_code(insert_code, copy_code)
  }
  // Block splitting: the command stream may be cut in two, each half carrying its
  // own prefix code. Where the cut falls is the only choice the format leaves
  // open, and it is a real choice — a cut that saves data bits but pays for a
  // second tree is a loss, so the search weighs both.
  let cut = if split && total_cmds >= 2 {
    best_cut(codes, total_cmds)
  } else {
    total_cmds
  }
  let split_here = cut < total_cmds
  let commands0 = FixedArray::make(704, 0)
  let commands1 = FixedArray::make(704, 0)
  for i in 0..<total_cmds {
    if i < cut {
      commands0[codes[i]] += 1
    } else {
      commands1[codes[i]] += 1
    }
  }
  // Literal codes. One code for the whole alphabet is what every writer before
  // this one did; the context model asks instead which of 64 sub-alphabets each
  // literal falls in and groups those that want the same code, refusing the whole
  // exercise when a second code does not pay for its description.
  let lit = build_literal_codes(
    ctx_hist, literals, lit_pos, data, mode, contexts, split,
  )
  let lit_blocks = lit.blocks
  let lit_cut = lit.cut
  let lit_total = lit.total
  let lit_map = lit.map
  let lit_trees = lit.trees
  let lit_n = lit_pos.length()
  let (lc0, lb0, le0) = block_len_code(lit_cut)
  let (lc1, lb1, le1) = block_len_code(lit_n - lit_cut)
  let lit_type_widths = FixedArray::make(4, 0)
  lit_type_widths[2] = 1
  lit_type_widths[3] = 1
  let lit_type_codes = canonical_codes(lit_type_widths, 4)
  let lit_size_widths = FixedArray::make(26, 0)
  lit_size_widths[lc0] = 1
  lit_size_widths[lc1] = 1
  let lit_size_single = lc0 == lc1
  let lit_size_codes = canonical_codes(lit_size_widths, 26)
  let command_tree0 = Tree::of(commands0, 15)
  let mut command_tree1 = command_tree0
  if split_here {
    command_tree1 = Tree::of(commands1, 15)
  }
  let distance_tree = Tree::of(offsets, 15)
  // The two small trees a split needs: one over block types (the two explicit
  // ones, and the "recent" spellings the format also allows), and one over the
  // length ranges the format codes. A single-symbol size tree costs no bits for
  // its code, which is what `emit_block_len` guards.
  let type_widths = FixedArray::make(4, 0)
  type_widths[2] = 1
  type_widths[3] = 1
  let type_codes = canonical_codes(type_widths, 4)
  let (c0, b0, e0) = block_len_code(cut)
  let (c1, b1, e1) = block_len_code(total_cmds - cut)
  let size_widths = FixedArray::make(26, 0)
  size_widths[c0] = 1
  size_widths[c1] = 1
  let size_single = c0 == c1
  let size_codes = canonical_codes(size_widths, 26)

  w.put(0, 1) // not the last meta-block
  let nibbles = nibble_count(span)
  w.put(nibbles - 4, 2)
  let stored = span - 1
  for i in 0..<nibbles {
    w.put((stored >> (i * 4)) & 0xF, 4)
  }
  w.put(0, 1) // compressed, not stored
  if lit_blocks == 2 {
    w.put(1, 1) // literals: two block types
    w.put(0, 3)
    write_prefix(w, lit_type_widths, 4)
    write_prefix(w, lit_size_widths, 26)
    emit_block_len(
      w, lit_size_widths, lit_size_codes, lit_size_single, lc0, lb0, le0,
    )
  } else {
    w.put(0, 1) // literals: one block type
  }
  if split_here {
    w.put(1, 1) // commands: two block types
    w.put(0, 3)
    write_prefix(w, type_widths, 4)
    write_prefix(w, size_widths, 26)
    emit_block_len(w, size_widths, size_codes, size_single, c0, b0, e0)
  } else {
    w.put(0, 1) // commands: one block type
  }
  w.put(0, 1) // distances: one block type
  w.put(0, 6) // NPOSTFIX 0, NDIRECT 0
  // One context mode per literal block type, even when both are the same: the
  // format has no way to share them.
  for _ in 0..<lit_blocks {
    w.put(mode, 2)
  }
  if lit_total <= 1 {
    w.put(0, 1) // one literal code everywhere
  } else {
    write_count(w, lit_total - 1)
    w.put(0, 1) // the map has no run-length escape
    let map_hist = FixedArray::make(lit_total, 0)
    for c in 0..<(lit_blocks * 64) {
      map_hist[lit_map[c]] += 1
    }
    let map_tree = Tree::of(map_hist, 15)
    write_prefix(w, map_tree.widths, lit_total)
    for c in 0..<(lit_blocks * 64) {
      map_tree.write(w, lit_map[c])
    }
    w.put(0, 1) // the map is not move-to-front coded
  }
  w.put(0, 1) // one distance code everywhere
  for t in lit_trees {
    write_prefix(w, t.widths, 256)
  }
  write_prefix(w, command_tree0.widths, 704)
  if split_here {
    write_prefix(w, command_tree1.widths, 704)
  }
  write_prefix(w, distance_tree.widths, 64)
  // The ring starts again where the format starts it: the codes written have to
  // be the ones the histogram counted, and that count began from this state.
  ring[0] = 16
  ring[1] = 15
  ring[2] = 11
  ring[3] = 4
  last = 0
  cursor = at
  index = 0
  // How many literals have been written, which is what the literal block switch
  // counts.
  let mut lit_seen = 0
  for step in steps {
    if split_here && index == cut {
      write_code(w, type_widths, type_codes, 3)
      emit_block_len(w, size_widths, size_codes, size_single, c1, b1, e1)
    }
    let (insert_code, insert_extra) = length_code(insert_offsets, step.insert)
    let (copy_code, copy_extra) = length_code(copy_offsets, step.copy)
    let tree = if split_here && index >= cut {
      command_tree1
    } else {
      command_tree0
    }
    let distance = step_distance(step, cursor + step.insert, reach)
    let mut code = short_distance_code(distance, ring, last)
    if code < 0 {
      let (explicit, _, _) = distance_codes.code(distance)
      code = explicit
    }
    let implicit = if code == 0 {
      implicit_command_code(insert_code, copy_code)
    } else {
      -1
    }
    tree.write(
      w,
      if implicit >= 0 {
        implicit
      } else {
        command_code(insert_code, copy_code)
      },
    )
    w.put(insert_extra, insert_bits[insert_code])
    w.put(copy_extra, copy_bits[copy_code])
    for i in 0..<step.insert {
      let byte = data[cursor + i].to_int()
      if lit_blocks == 2 && lit_seen == lit_cut {
        write_code(w, lit_type_widths, lit_type_codes, 3)
        emit_block_len(
          w, lit_size_widths, lit_size_codes, lit_size_single, lc1, lb1, le1,
        )
      }
      if lit_total <= 1 {
        lit_trees[0].write(w, byte)
      } else {
        let block = if lit_seen < lit_cut { 0 } else { 1 }
        lit_trees[lit_map[block * 64 + literal_context(data, cursor + i, mode)]].write(
          w, byte,
        )
      }
      lit_seen += 1
    }
    cursor += step.insert
    if implicit < 0 {
      distance_tree.write(w, code)
      if code >= 16 {
        let (_, extra, value) = distance_codes.code(distance)
        w.put(value, extra)
      }
    }
    last = remember_distance(distance, code, step.dict >= 0, ring, last)
    cursor += step.taken
    index += 1
  }
  // The tail: literals up to the end of the meta-block, and a copy that is never
  // performed because the length runs out first. When there is no tail the last
  // real command already finished the block, and writing this command anyway
  // would leave its symbol in the stream for the *next* meta-block to read.
  if tail > 0 {
    if split_here && steps.length() == cut {
      write_code(w, type_widths, type_codes, 3)
      emit_block_len(w, size_widths, size_codes, size_single, c1, b1, e1)
    }
    let (insert_code, insert_extra) = length_code(insert_offsets, tail)
    let (copy_code, _) = length_code(copy_offsets, 2)
    let tree = if split_here && steps.length() >= cut {
      command_tree1
    } else {
      command_tree0
    }
    tree.write(w, command_code(insert_code, copy_code))
    w.put(insert_extra, insert_bits[insert_code])
    for i in 0..<tail {
      let byte = data[cursor + i].to_int()
      if lit_blocks == 2 && lit_seen == lit_cut {
        write_code(w, lit_type_widths, lit_type_codes, 3)
        emit_block_len(
          w, lit_size_widths, lit_size_codes, lit_size_single, lc1, lb1, le1,
        )
      }
      if lit_total <= 1 {
        lit_trees[0].write(w, byte)
      } else {
        let block = if lit_seen < lit_cut { 0 } else { 1 }
        lit_trees[lit_map[block * 64 + literal_context(data, cursor + i, mode)]].write(
          w, byte,
        )
      }
      lit_seen += 1
    }
  }
}
