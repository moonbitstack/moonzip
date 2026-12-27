///|
/// Every candidate copy at every position, in one pass over the chain.
///
/// The chain is walked newest-first, as the greedy walk walks it, so a candidate
/// that beats the best length so far is also the nearest distance that reaches
/// that length: the list is increasing in length and the distances it holds are
/// the ones that first got there. A copy shorter than the next candidate's is
/// priced at the nearer distance, which is what makes the list worth more than
/// its first entry.
fn gather(
  buf : Array[Byte],
  from : Int32,
  to : Int32,
  window : Int32,
  finder : Finder,
  blen : FixedArray[Int32],
  bdist : FixedArray[Int32],
  bcnt : FixedArray[Int32],
) -> Unit {
  let n = to
  let head = Array::make(1 << 15, -1)
  let prev = Array::make(if buf.length() > 0 { buf.length() } else { 1 }, -1)
  // The retained window goes into the chain first, or the first block of a
  // stream could not match against anything before it.
  let mut i = 0
  while i < from {
    if i + min_match <= n {
      let h = hash3(buf, i)
      prev.unsafe_set(i, head.unsafe_get(h))
      head.unsafe_set(h, i)
    }
    i += 1
  }
  i = from
  while i < n {
    // A position this close to the end of the block has no room left for a
    // match, which is what `hash3` and the candidate walk would read past:
    // those positions keep no candidates and go out as literals.
    if i + min_match <= n {
      let cap = if n - i < max_match { n - i } else { max_match }
      let h = hash3(buf, i)
      let mut j = head.unsafe_get(h)
      prev.unsafe_set(i, j)
      head.unsafe_set(h, i)
      let mut best = 0
      let mut count = 0
      let mut left = finder.depth
      let slot = (i - from) * opt_candidates
      while j >= 0 && left > 0 && count < opt_candidates {
        let dist = i - j
        if dist > window {
          break
        }
        // The byte just past the best match so far decides whether this
        // candidate can beat it, before a single byte is compared.
        if buf.unsafe_get(j + best) == buf.unsafe_get(i + best) {
          let mut len = 0
          while len < cap && buf.unsafe_get(j + len) == buf.unsafe_get(i + len) {
            len += 1
          }
          if len > best && len >= min_match {
            blen.unsafe_set(slot + count, len)
            bdist.unsafe_set(slot + count, dist)
            count += 1
            best = len
            if len >= cap {
              break
            }
          }
        }
        j = prev.unsafe_get(j)
        left -= 1
      }
      bcnt.unsafe_set(i - from, count)
    } else {
      prev.unsafe_set(i, -1)
    }
    i += 1
  }
}

///|
/// Level 0: the input verbatim in stored blocks (RFC 1951 §3.2.4). A stored
/// block carries at most 65535 bytes, so a longer input takes several.
fn stored_blocks(data : BytesView) -> Bytes {
  let bw = BitWriter::new()
  let buf = data.to_array()
  write_stored(bw, buf, 0, buf.length(), true)
  bw.finish()
}

///|
/// What a stored block costs: three bits of header, padding to the byte
/// boundary, sixteen bits of length and sixteen of its complement, then the
/// bytes themselves — per 65535-byte block.
fn stored_cost(n : Int32) -> Int32 {
  let blocks = if n == 0 { 1 } else { (n + 65534) / 65535 }
  blocks * (5 + 32) + n * 8
}

///|
/// What the fixed table costs over these tokens, the end-of-block code
/// included.
fn fixed_cost(lens : Array[Int32], dists : Array[Int32]) -> Int32 {
  let mut bits = 7
  for i in 0..<lens.length() {
    if lens[i] == 0 {
      let (_, width) = fixed_code(dists[i])
      bits += width
    } else {
      let li = length_index(lens[i])
      let (_, width) = fixed_code(257 + li)
      bits += width + length_extra[li]
      let dc = distance_index(dists[i])
      bits += 5 + dist_extra[dc]
    }
  }
  bits
}

///|
/// The stored form, which no code table touches.
fn write_stored(
  bw : BitWriter,
  buf : Array[Byte],
  from : Int32,
  to : Int32,
  last : Bool,
) -> Unit {
  let n = to
  let mut at = from
  let mut first = true
  while at < n || first {
    let len = if n - at > 65535 { 65535 } else { n - at }
    first = false
    let last = last && at + len >= n
    bw.bits(if last { 1 } else { 0 }, 1)
    bw.bits(0, 2)
    while bw.held != 0 {
      bw.bits(0, 1)
    }
    bw.bits(len, 16)
    bw.bits(len ^ 0xFFFF, 16)
    bw.raw_range(buf, at, at + len)
    at += len
  }
}

///|
/// The fixed form: the table every reader has, so the block carries no code
/// tables of its own.
fn write_fixed(
  bw : BitWriter,
  lens : Array[Int32],
  dists : Array[Int32],
  last : Bool,
) -> Unit {
  bw.bits(if last { 1 } else { 0 }, 1)
  bw.bits(1, 2)
  for i in 0..<lens.length() {
    if lens[i] == 0 {
      emit(bw, dists[i])
    } else {
      emit_match(bw, lens[i], dists[i])
    }
  }
  emit(bw, 256)
}

///|
/// The dynamic form: the block carries the widths of both alphabets, run-length
/// coded over a third alphabet of nineteen symbols, and the data under codes
/// built from those widths (RFC 1951 §3.2.7).
fn write_dynamic(
  bw : BitWriter,
  lens : Array[Int32],
  dists : Array[Int32],
  last : Bool,
) -> Unit {
  let lit_freq = Array::make(286, 0)
  let dist_freq = Array::make(30, 0)
  lit_freq[256] = 1
  for i in 0..<lens.length() {
    if lens[i] == 0 {
      lit_freq[dists[i]] += 1
    } else {
      lit_freq[257 + length_index(lens[i])] += 1
      dist_freq[distance_index(dists[i])] += 1
    }
  }
  // A distance alphabet with nothing in it still needs one code, so that the
  // table a decoder builds from these widths is well formed.
  let mut any_distance = false
  for i in 0..<30 {
    if dist_freq[i] > 0 {
      any_distance = true
    }
  }
  if !any_distance {
    dist_freq[0] = 1
  }
  let lit_len = code_lengths(lit_freq, 15)
  let dist_len = code_lengths(dist_freq, 15)
  let lit_code = canonical(lit_len, 286, 15)
  let dist_code = canonical(dist_len, 30, 15)
  let nlit = reach(lit_len, 286, 257)
  let ndist = reach(dist_len, 30, 1)
  // The widths themselves, as the code-length alphabet sees them.
  let cl_syms : Array[Int32] = []
  let cl_extra : Array[Int32] = []
  let cl_vals : Array[Int32] = []
  let mut at = 0
  while at < nlit + ndist {
    let value = if at < nlit { lit_len[at] } else { dist_len[at - nlit] }
    let mut run = 1
    while at + run < nlit + ndist &&
          (if at + run < nlit {
            lit_len[at + run]
          } else {
            dist_len[at + run - nlit]
          }) ==
          value {
      run += 1
    }
    let whole = run
    if value == 0 {
      // A run of zeros: symbol 17 repeats three to ten, symbol 18 eleven to
      // 138. A remainder of one or two goes out as itself.
      while run >= 3 {
        if run >= 11 {
          let take = if run > 138 { 138 } else { run }
          cl_syms.push(18)
          cl_extra.push(7)
          cl_vals.push(take - 11)
          run -= take
        } else {
          cl_syms.push(17)
          cl_extra.push(3)
          cl_vals.push(run - 3)
          run = 0
        }
      }
      for _ in 0..<run {
        cl_syms.push(0)
        cl_extra.push(0)
        cl_vals.push(0)
      }
    } else {
      // Any other run: the value once, then symbol 16 for repeats of three to
      // six of whatever came before.
      cl_syms.push(value)
      cl_extra.push(0)
      cl_vals.push(0)
      run -= 1
      while run >= 3 {
        let take = if run > 6 { 6 } else { run }
        cl_syms.push(16)
        cl_extra.push(2)
        cl_vals.push(take - 3)
        run -= take
      }
      for _ in 0..<run {
        cl_syms.push(value)
        cl_extra.push(0)
        cl_vals.push(0)
      }
    }
    at += whole
  }
  let cl_freq = Array::make(19, 0)
  for s in cl_syms {
    cl_freq[s] += 1
  }
  let cl_len = code_lengths(cl_freq, 7)
  let cl_code = canonical(cl_len, 19, 7)
  let mut ncode = 4
  for p in 0..<19 {
    if cl_len[length_order[p]] != 0 {
      ncode = p + 1
    }
  }
  if ncode < 4 {
    ncode = 4
  }
  bw.bits(if last { 1 } else { 0 }, 1)
  bw.bits(2, 2)
  bw.bits(nlit - 257, 5)
  bw.bits(ndist - 1, 5)
  bw.bits(ncode - 4, 4)
  for p in 0..<ncode {
    bw.bits(cl_len[length_order[p]], 3)
  }
  let lit_pack = pack_codes(lit_code, lit_len, 286)
  let dist_pack = pack_codes(dist_code, dist_len, 30)
  // The code lengths of this block's own tables: a few dozen symbols, written
  // through the slow spelling because nothing here is on a hot path.
  for i in 0..<cl_syms.length() {
    let s = cl_syms[i]
    bw.huff(cl_code[s], cl_len[s])
    if cl_extra[i] > 0 {
      bw.bits(cl_vals[i], cl_extra[i])
    }
  }
  for i in 0..<lens.length() {
    let len = lens[i]
    let distance = dists[i]
    if len == 0 {
      let entry = lit_pack[distance]
      bw.bits(entry >> 5, entry & 31)
    } else {
      let li = length_index(len)
      let entry = lit_pack[257 + li]
      bw.bits(entry >> 5, entry & 31)
      let le = length_extra[li]
      if le > 0 {
        bw.bits(len - length_base[li], le)
      }
      let dc = distance_index(distance)
      let packed = dist_pack[dc]
      bw.bits(packed >> 5, packed & 31)
      let de = dist_extra[dc]
      if de > 0 {
        bw.bits(distance - dist_base[dc], de)
      }
    }
  }
  let eob = lit_pack[256]
  bw.bits(eob >> 5, eob & 31)
}

///|
/// The fixed table with each code already reversed for the stream's bit order,
/// packed as `reversed << 5 | width`. Built once; the writer asks it per symbol
/// and never reverses anything again.
let fixed_table : FixedArray[Int32] = {
  let out = FixedArray::make(288, 0)
  for sym in 0..<288 {
    let (code, width) = fixed_code(sym)
    let mut flipped = 0
    for i in 0..<width {
      flipped = (flipped << 1) | ((code >> i) & 1)
    }
    out[sym] = (flipped << 5) | width
  }
  out
}
