///|
/// Which of the 64 literal sub-alphabets the byte at `at` belongs to.
///
/// The reader computes this from the bytes it has already produced, so the writer
/// has to look at the same two bytes of the input — at the start of the stream
/// there are none, and both sides agree that a missing byte is zero.
fn literal_context(data : BytesView, at : Int32, mode : Int32) -> Int32 {
  let before = if at > 0 { data[at - 1].to_int() } else { 0 }
  let further = if at > 1 { data[at - 2].to_int() } else { 0 }
  context_id(mode, before, further)
}

///|
/// The bits a code description costs, measured rather than estimated.
///
/// Writing the candidate to a throwaway writer and counting what it put there is
/// both exact and cheap — a few hundred bits — and it is what makes the two
/// searches honest. An estimate of "so much per used symbol" is wrong by enough
/// that it accepts splits which then come out larger than the stream they were
/// supposed to shrink.
fn tree_bits(widths : FixedArray[Int32], alphabet : Int32) -> Int32 {
  let w = BitWriter::new()
  write_prefix(w, widths, alphabet)
  w.count()
}

///|
/// The bits a histogram spends under the code built from it.
///
/// A single-symbol code spends no data bits at all — the reader gets the symbol
/// from the block type and reads nothing — so the whole cost is its description.
fn tree_cost(
  counts : FixedArray[Int32],
  tree : Tree,
  alphabet : Int32,
) -> Int32 {
  let description = tree_bits(tree.widths, alphabet)
  if tree.single {
    return description
  }
  let mut bits = 0
  for i in 0..<counts.length() {
    bits += counts[i] * tree.widths[i]
  }
  bits + description
}

///|
/// The literal codes for one meta-block: how many block types the literal stream
/// is cut into, and the codes that serve them.
priv struct LiteralCodes {
  blocks : Int32
  cut : Int32
  total : Int32
  map : FixedArray[Int32]
  trees : Array[Tree]
}

///|
/// Build the literal codes, cutting the literal stream in two when that pays.
///
/// The context model already gives each of the 64 sub-alphabets the code it wants,
/// so a second block type is only worth its two context maps and its extra trees
/// when the two halves of the stream are different *kinds* of text — prose then a
/// table, say. The test is the same one the other searches use: price both
/// arrangements exactly and take the cheaper, which is allowed to be the one-block
/// arrangement it started from.
fn build_literal_codes(
  ctx_hist : FixedArray[Int32],
  literals : FixedArray[Int32],
  lit_pos : Array[Int32],
  data : BytesView,
  mode : Int32,
  contexts : Bool,
  split : Bool,
) -> LiteralCodes {
  let n = lit_pos.length()
  if !contexts {
    return {
      blocks: 1,
      cut: n,
      total: 1,
      map: FixedArray::make(64, 0),
      trees: [Tree::of(literals, 15)],
    }
  }
  let (whole_codes, whole_map) = group_contexts(ctx_hist)
  let mut blocks = 1
  let mut cut = n
  let mut first = ctx_hist
  let mut second = FixedArray::make(1, 0)
  let mut codes0 = whole_codes
  let mut map0 = whole_map
  let mut codes1 = 0
  let mut map1 = FixedArray::make(64, 0)
  let mut best = cluster_cost(ctx_hist, whole_map, whole_codes)
  // Two candidate cuts, because the two natural ones disagree. Half the literals
  // is half the work; half the *input* is half the content, and on a body that is
  // prose followed by something else the two land in very different places — the
  // prose half produces most of the matches and few of the literals.
  if split && n >= 512 {
    let middle = (lit_pos[0] + lit_pos[n - 1]) / 2
    let mut by_position = 1
    for i in 0..<n {
      if lit_pos[i] < middle {
        by_position = i + 1
      }
    }
    let candidates : Array[Int32] = [n / 2, by_position]
    for half in candidates {
      if half < 1 || half >= n {
        continue
      }
      let a = FixedArray::make(64 * 256, 0)
      let b = FixedArray::make(64 * 256, 0)
      for i in 0..<n {
        let at = lit_pos[i]
        let slot = literal_context(data, at, mode) * 256 + data[at].to_int()
        if i < half {
          a[slot] += 1
        } else {
          b[slot] += 1
        }
      }
      let (ca, ma) = group_contexts(a)
      let (cb, mb) = group_contexts(b)
      let two = cluster_cost(a, ma, ca) + cluster_cost(b, mb, cb)
      if two < best {
        best = two
        blocks = 2
        cut = half
        first = a
        second = b
        codes0 = ca
        map0 = ma
        codes1 = cb
        map1 = mb
      }
    }
  }
  let total = codes0 + codes1
  let map = FixedArray::make(blocks * 64, 0)
  for c in 0..<64 {
    map[c] = map0[c]
  }
  if blocks == 2 {
    for c in 0..<64 {
      map[64 + c] = codes0 + map1[c]
    }
  }
  let trees : Array[Tree] = []
  for g in 0..<total {
    let h = FixedArray::make(256, 0)
    for c in 0..<64 {
      if map[c] == g {
        let base = c * 256
        for x in 0..<256 {
          h[x] += first[base + x]
        }
      }
      if blocks == 2 && map[64 + c] == g {
        let base = c * 256
        for x in 0..<256 {
          h[x] += second[base + x]
        }
      }
    }
    trees.push(Tree::of(h, 15))
  }
  { blocks, cut, total, map, trees, }
}

///|
/// Where to cut the command stream, or its length when no cut pays.
///
/// A split only earns its second tree when the two halves are different kinds of
/// command stream — a run of small copies followed by a run of long ones, say. So
/// this compares a single code against sampled cuts and keeps the best only if it
/// beats not splitting at all. The sample is coarse on purpose: the cost curve is
/// smooth, and building two codes at every one of a hundred thousand positions
/// would make quality eleven quadratic in the block size.
fn best_cut(codes : FixedArray[Int32], total : Int32) -> Int32 {
  let whole = FixedArray::make(704, 0)
  for i in 0..<total {
    whole[codes[i]] += 1
  }
  let whole_tree = Tree::of(whole, 15)
  let mut best_cost = tree_cost(whole, whole_tree, 704)
  let left = FixedArray::make(704, 0)
  let right = FixedArray::make(704, 0)
  for i in 0..<total {
    right[codes[i]] += 1
  }
  let stride = if total > 64 { total / 64 } else { 1 }
  let mut best = total
  let mut at = 1
  while at < total {
    let moved = codes[at - 1]
    left[moved] += 1
    right[moved] -= 1
    // Nothing useful lives near either end: a cut there is one code plus a stub.
    if (at % stride == 0 || at == total - 1) &&
      at >= stride / 2 &&
      total - at >= stride / 2 {
      let ltree = Tree::of(left, 15)
      let rtree = Tree::of(right, 15)
      let cost = tree_cost(left, ltree, 704) + tree_cost(right, rtree, 704)
      if cost < best_cost {
        best_cost = cost
        best = at
      }
    }
    at += 1
  }
  best
}

///|
/// The distance a step's copy is written with.
///
/// A back-reference carries its own. A dictionary reference is measured from the
/// bytes that exist when the copy happens, which is `(emitted, window)` with one
/// added to tell the reader "past the window" and the address above that — so the
/// same step has no fixed distance until the writer reaches it.
fn step_distance(step : Step, emitted : Int32, reach : Int32) -> Int32 {
  if step.dict < 0 {
    return step.distance
  }
  let now = if emitted < reach { emitted } else { reach }
  now + 1 + step.dict
}

///|
/// Write a count of block types or context codes, the inverse of `read_count`.
///
/// Zero is one bit. Everything else is a length prefix and a payload: one, then
/// three bits naming how many payload bits follow. The payload is the value with
/// its top bit removed, so each width covers a doubling.
fn write_count(w : BitWriter, value : Int32) -> Unit {
  if value == 0 {
    w.put(0, 1)
    return
  }
  w.put(1, 1)
  if value == 1 {
    w.put(0, 3)
    return
  }
  let mut width = 1
  while 1 << (width + 1) <= value {
    width += 1
  }
  w.put(width, 3)
  w.put(value - (1 << width), width)
}

///|
/// The length-range code and extra bits for a block length, the inverse of what
/// the reader does with `block_len_offset` and `block_len_bits`.
fn block_len_code(len : Int32) -> (Int32, Int32, Int32) {
  for c in 0..<26 {
    let lo = block_len_offset[c]
    if len >= lo && len < lo + (1 << block_len_bits[c]) {
      return (c, block_len_bits[c], len - lo)
    }
  }
  (25, block_len_bits[25], len - block_len_offset[25])
}

///|
/// Write a block length under a size tree that may be a single symbol, in which
/// case the reader assigns it width zero and the code itself costs no bits.
fn emit_block_len(
  w : BitWriter,
  widths : FixedArray[Int32],
  codes : FixedArray[Int32],
  single : Bool,
  c : Int32,
  bits : Int32,
  extra : Int32,
) -> Unit {
  if !single {
    write_code(w, widths, codes, c)
  }
  w.put(extra, bits)
}

///|
/// How many four-bit groups a meta-block length needs: at least four, and the top
/// group must be non-zero, or the reader rejects the padding.
fn nibble_count(length : Int32) -> Int32 {
  let mut nibbles = 4
  while nibbles < 7 && length - 1 >= 1 << (nibbles * 4) {
    nibbles += 1
  }
  nibbles
}

///|
/// Greedy LZ77 over a hash chain, four bytes hashed to 16 bits.
///
/// The chain is what makes the difference between "finds the repeats in a line"
/// and "finds the repeats in a file": a single hash slot always returns the most
/// recent occurrence of a four-byte prefix, which on periodic text is the worst
/// one — 46 bytes back instead of 11,546. Walking a handful of candidates costs a
/// few comparisons and finds the long match.
///
/// `chain` is a ring over the last `CHAIN_SIZE` positions, shared across
/// meta-blocks so that a match can reach into the previous one; a stale entry is
/// caught by the distance check, not by clearing the table.
const CHAIN_SIZE : Int32 = 1 << 20

///|
/// Stop walking once a match this long is in hand. Past it the extra bits a
/// longer match saves are smaller than the time spent looking for one.
const NICE_LENGTH : Int32 = 4096

///|
fn chain_size() -> Int32 {
  CHAIN_SIZE
}
