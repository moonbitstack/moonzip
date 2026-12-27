///|
/// The greedy walk: the longest match at the position the parse lands on.
///
fn greedy_parse(
  buf : Array[Byte],
  words : BytesView,
  from : Int32,
  to : Int32,
  window : Int32,
  finder : Finder,
) -> (Array[Int32], Array[Int32]) {
  let n = to
  let lens : Array[Int32] = []
  let dists : Array[Int32] = []
  let head = Array::make(1 << 15, -1)
  let prev = Array::make(if buf.length() > 0 { buf.length() } else { 1 }, -1)
  // The retained window goes into the chains first, or the first block of a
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
    let mut best_len = 0
    let mut best_dist = 0
    if i + min_match <= n {
      let cap = if n - i < max_match { n - i } else { max_match }
      let h = hash3(buf, i)
      // The head of the chain before this position joins it, so that the search
      // never offers the byte string itself as a match at distance zero.
      let mut j = head.unsafe_get(h)
      prev.unsafe_set(i, j)
      head.unsafe_set(h, i)
      let mut left = finder.depth
      let mut cut = false
      while j >= 0 && left > 0 {
        let dist = i - j
        if dist > window {
          break
        }
        // The byte just past the best match so far decides whether this
        // candidate can beat it, before a single byte is compared.
        if buf.unsafe_get(j + best_len) == buf.unsafe_get(i + best_len) {
          // Four bytes at a time: a load of the same word from both sides
          // answers four byte comparisons at once, and a mismatch is settled by
          // the byte loop below, which never runs past the first unequal byte.
          let mut len = 0
          while len + 4 <= cap &&
                words.unsafe_read_uint32_le(j + len) ==
                words.unsafe_read_uint32_le(i + len) {
            len += 4
          }
          while len < cap && buf.unsafe_get(j + len) == buf.unsafe_get(i + len) {
            len += 1
          }
          if len > best_len {
            best_len = len
            best_dist = dist
            if len >= cap || len >= finder.nice {
              break
            }
            // A match this long is already good; the rest of the chain is
            // unlikely to beat it by enough to pay for the walk.
            if !cut && len >= finder.good && finder.good > 0 {
              left = left >> 2
              cut = true
            }
          }
        }
        j = prev.unsafe_get(j)
        left -= 1
      }
    }
    let taken = if best_len >= min_match {
      lens.push(best_len)
      dists.push(best_dist)
      best_len
    } else {
      lens.push(0)
      dists.push(buf[i].to_int())
      1
    }
    // Every position inside a match still goes into the chain, or the next
    // match cannot start in the middle of this one. The position this step
    // started at is already in.
    let mut k = 1
    while k < taken {
      let at = i + k
      if at + min_match <= n {
        let h = hash3(buf, at)
        prev.unsafe_set(at, head.unsafe_get(h))
        head.unsafe_set(h, at)
      }
      k += 1
    }
    i += taken
  }
  (lens, dists)
}

// ------------------------------------------------------------ the optimal parse

///|
/// The price scale the optimal parse works in: four fractional bits, because the
/// difference between two parses on a block is a few hundred bits spread over
/// thousands of decisions, and whole bits round them all to the same value.
let price_scale : Int32 = 16

///|
/// The price of a symbol the round's code does not assign a width to — the round
/// never emitted it. High, but not infinite: a parse that refused a symbol the
/// last round missed could never introduce it, and the first round's set is the
/// greedy parse's, which is a sound one.
let unseen_price : Int32 = 15 * price_scale

///|
/// How many candidate copies are kept at each position: each strictly longer than
/// the one before it, at the nearest distance that reaches it. That set is where
/// a longer match at a farther distance meets a shorter one close by — the trade
/// the greedy walk resolves for the longer one alone.
let opt_candidates : Int32 = 16

///|
/// A block this big still takes the optimal walk on every target in reasonable
/// time; past it the parse falls back to the greedy walk, because the tables the
/// walk keeps are linear in the block. The streaming writer's blocks are far
/// smaller, so this only bounds a very large one-shot.
let opt_block_limit : Int32 = 1 << 17

///|
/// How many times the block is re-walked, each round priced from the round
/// before: a parse chosen for one set of codes is re-priced for the codes it
/// itself produced, and the two converge in three.
let opt_rounds : Int32 = 3

///|
/// The width a literal/length symbol has in this round's code, or the price of
/// an unseen one.
fn lit_price(widths : FixedArray[Int32], sym : Int32) -> Int32 {
  let w = widths[sym]
  if w > 0 {
    w * price_scale
  } else {
    unseen_price
  }
}

///|
/// The width a distance symbol has in this round's code, or the price of an
/// unseen one.
fn dist_price(widths : FixedArray[Int32], sym : Int32) -> Int32 {
  let w = widths[sym]
  if w > 0 {
    w * price_scale
  } else {
    unseen_price
  }
}

///|
/// The code lengths a parse's tokens would give the block: the same counts the
/// dynamic writer counts, so the price a round pays is the price the block the
/// round's parse would emit actually pays.
fn widths_of(
  lens : Array[Int32],
  dists : Array[Int32],
) -> (FixedArray[Int32], FixedArray[Int32]) {
  let lit_freq = Array::make(286, 0)
  let dist_freq = Array::make(30, 0)
  // The end-of-block code is in every block, so it is in the counts too.
  lit_freq[256] = 1
  for i in 0..<lens.length() {
    if lens[i] == 0 {
      lit_freq[dists[i]] += 1
    } else {
      lit_freq[257 + length_index(lens[i])] += 1
      dist_freq[distance_index(dists[i])] += 1
    }
  }
  let mut any_distance = false
  for i in 0..<30 {
    if dist_freq[i] > 0 {
      any_distance = true
    }
  }
  if !any_distance {
    dist_freq[0] = 1
  }
  (code_lengths(lit_freq, 15), code_lengths(dist_freq, 15))
}

///|
/// What the best form of these tokens costs, the way the block writer measures
/// it: stored, fixed, and the dynamic candidate written out, keeping the
/// smallest. The greedy and the optimal parses are compared on this, so the
/// answer is the size of the block that would actually be written, not of an
/// encoding the block would not take.
fn best_form_bits(
  span : Int32,
  lens : Array[Int32],
  dists : Array[Int32],
) -> Int32 {
  let stored = stored_cost(span)
  let fixed = fixed_cost(lens, dists)
  let probe = BitWriter::new()
  write_dynamic(probe, lens, dists, true)
  let dynam = probe.count
  let m = if fixed < stored { fixed } else { stored }
  if dynam < m {
    dynam
  } else {
    m
  }
}

///|
/// The optimal parse: the block is re-walked a few times, each round priced from
/// the codes the walk before produced, and the one that comes out smallest is
/// kept. The greedy parse is always among the candidates, so this writes no more
/// than it does — a round that does not win is dropped, and the greedy parse is
/// what a body of one repeated byte, or of noise, keeps.
fn optimal(
  buf : Array[Byte],
  from : Int32,
  to : Int32,
  window : Int32,
  finder : Finder,
  greedy : (Array[Int32], Array[Int32]),
) -> (Array[Int32], Array[Int32]) {
  let span = to - from
  let mut best = greedy
  let mut best_bits = best_form_bits(span, greedy.0, greedy.1)
  // The prices start from the greedy parse's own code, because that is the set
  // of symbols a first walk is known to need.
  let w0 = widths_of(greedy.0, greedy.1)
  let mut lit_w = w0.0
  let mut dist_w = w0.1
  for _ in 0..<opt_rounds {
    let (lens, dists) = optimal_round(
      buf, from, to, window, finder, lit_w, dist_w,
    )
    let bits = best_form_bits(span, lens, dists)
    if bits < best_bits {
      best_bits = bits
      best = (lens, dists)
    }
    let w = widths_of(lens, dists)
    lit_w = w.0
    dist_w = w.1
  }
  best
}

///|
/// One round: the cheapest way to reach every position of the block, priced from
/// this round's code.
///
/// A token costs what it costs on its own — a literal at its byte's width, a
/// match at its length and distance widths, the width the code assigns — and the
/// price of a token does not depend on the path that got to it. That is what
/// makes the walk one state: `cost[i]` is the cheapest price of having encoded
/// everything up to the i-th byte, and a step to a later position is one
/// subtraction away. The greedy walk, by contrast, is a state machine of one
/// choice, because it never prices the copy it is taking.
fn optimal_round(
  buf : Array[Byte],
  from : Int32,
  to : Int32,
  window : Int32,
  finder : Finder,
  lit_w : FixedArray[Int32],
  dist_w : FixedArray[Int32],
) -> (Array[Int32], Array[Int32]) {
  let span = to - from
  let blen = FixedArray::make(span * opt_candidates, 0)
  let bdist = FixedArray::make(span * opt_candidates, 0)
  let bcnt = FixedArray::make(span, 0)
  gather(buf, from, to, window, finder, blen, bdist, bcnt)
  let inf = 1 << 30
  let cost = FixedArray::make(span + 1, inf)
  let prev_len = FixedArray::make(span + 1, -1)
  let prev_dist = FixedArray::make(span + 1, 0)
  cost[0] = 0
  for i in 0..<span {
    let base = cost.unsafe_get(i)
    if base >= inf {
      continue
    }
    // The literal: one byte, at this byte's width.
    let li = base + lit_price(lit_w, buf.unsafe_get(from + i).to_int())
    if li < cost.unsafe_get(i + 1) {
      cost.unsafe_set(i + 1, li)
      prev_len.unsafe_set(i + 1, -1)
      prev_dist.unsafe_set(i + 1, 0)
    }
    // The copies: every candidate at this position, at the distance that reaches
    // it. A copy is a match of at least three bytes, which is what the format
    // codes, so the candidates below it are not here.
    let at = i * opt_candidates
    let cnt = bcnt.unsafe_get(i)
    for c in 0..<cnt {
      let len = blen.unsafe_get(at + c)
      let dist = bdist.unsafe_get(at + c)
      let li = length_index(len)
      let dc = distance_index(dist)
      let m = base +
        lit_price(lit_w, 257 + li) +
        length_extra[li] * price_scale +
        dist_price(dist_w, dc) +
        dist_extra[dc] * price_scale
      let stop = i + len
      if m < cost.unsafe_get(stop) {
        cost.unsafe_set(stop, m)
        prev_len.unsafe_set(stop, len)
        prev_dist.unsafe_set(stop, dist)
      }
    }
  }
  // Read the cheapest path back out: a position the match reached steps back by
  // the match's length, one the literal reached by one.
  let lens : Array[Int32] = []
  let dists : Array[Int32] = []
  let mut pos = span
  while pos > 0 {
    let l = prev_len.unsafe_get(pos)
    if l == -1 {
      lens.push(0)
      dists.push(buf.unsafe_get(from + pos - 1).to_int())
      pos = pos - 1
    } else {
      lens.push(l)
      dists.push(prev_dist.unsafe_get(pos))
      pos = pos - l
    }
  }
  // The path was read back from the end, so the tokens come out in reverse: a
  // second pass flips them into the order the writer expects.
  let n = lens.length()
  for i in 0..<(n / 2) {
    let j = n - 1 - i
    let tmp = lens[i]
    lens[i] = lens[j]
    lens[j] = tmp
    let td = dists[i]
    dists[i] = dists[j]
    dists[j] = td
  }
  (lens, dists)
}
