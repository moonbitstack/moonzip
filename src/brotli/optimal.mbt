// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The optimal parse.
///
/// Greedy matching answers "what is the longest copy here" at every position it
/// lands on. That is not the same question as "what is the cheapest way to reach
/// the end of the block", and on text the two answers differ by a few per cent of
/// the output: a two-byte shorter copy that leaves a four-byte match one position
/// later is worth taking, and a copy at a distance that buys four more bytes is
/// often not worth taking at all.
///
/// This walks the block once from front to back, keeping for every position the
/// cheapest price of reaching it and the step that got there. The prices come from
/// the previous round's prefix codes, so the parse and the codes converge
/// together: a symbol the last round emitted often is cheap and gets chosen again,
/// one it never emitted is dear.
///
/// Three things make it worth the walk, and each of them is about something the
/// obvious version of this search gets wrong.
///
/// **The insert run is a state.** "Cheapest way to reach position i" is not the
/// same as "cheapest way to reach i and then copy from i", because a command's
/// insert length is coded jointly with its copy length — an insert of one byte and
/// an insert of twelve sit in different command groups. So the search keeps, for
/// each position, the eight cheapest positions a command could have *ended* at,
/// ordered by how much they cost beyond coding the bytes in between as literals,
/// and tries the copies at this position from each of them. The three cheapest get
/// their match list walked; all eight get the ring.
///
/// **The ring of recent distances is part of the search.** A copy that names one
/// of the last four distances costs two to six bits for the distance instead of
/// five to twenty, and a copy near one of them costs six. Those distances are not
/// in the match list — the chain was built before the parse decided anything — so
/// each of the sixteen short codes is tried at every position, against the ring
/// the cheapest path to the start position would have left behind. The ring is
/// recovered from the path, not carried separately: every command remembers
/// whether its distance was a fresh one, and the chain of those is the ring.
///
/// **Every match the chain holds, not the longest at each distance.** See
/// `gather`.
///
/// Every round is returned rather than only the last, and the caller encodes each
/// of them: a price list cannot see what the code descriptions cost, and the parse
/// that looks cheapest is not always the one that comes out smallest.

///|
/// How many candidate copies are kept at each position: the longest match among
/// the newest candidates, then the next longer one, and so on, each at the nearest
/// distance that reaches it. A longer match farther away and a shorter one close
/// by are the interesting pair, and the slots hold the walk between them. The
/// reference keeps up to 128; the extra ones past thirty-two stopped paying for
/// their walk on every body measured, and each costs a relaxation.
const CANDIDATES : Int32 = 32

///|
/// The largest block the search will take, and the block size the caller splits
/// its input into at these qualities. The tables are about sixty bytes per input
/// byte — nine arrays of positions plus thirty-two candidates each — so a megabyte
/// is sixty megabytes, which is a compressor's budget and not a browser's.
const OPTIMAL_LIMIT : Int32 = 1 << 20

///|
/// How many start positions the search keeps at each position, and how many of
/// them it expands. Eight is the reference's number; five is how many of the eight
/// it tries copies from, because the sixth and later differ from the first by so
/// much that nothing they can reach is cheaper.
const QUEUE : Int32 = 8

///|
/// The cheapest way to reach a position, as a price in sixteenths of a bit.
///
/// Four fractional bits, because the difference between two parses on a block of
/// a hundred kilobytes is a few hundred bits spread over a hundred thousand
/// decisions: integer bits round every one of them to the same value and the
/// search stops being able to tell two paths apart.
let price_scale : Int32 = 16

///|
/// What a symbol costs when the previous round's code has no width for it — the
/// round never emitted it. Not infinite: a parse that refuses to touch a symbol
/// the last round missed can never introduce one, and the first round of a block
/// would be fixed for good.
let unseen_price : Int32 = 15 * price_scale

///|
/// How many of the queue's entries are expanded at all.
const EXPAND : Int32 = 5

///|
/// Past this copy length only the longest copy at a distance is tried. The
/// reference's number: a copy that long is one command either way, and walking the
/// thousand lengths below it changes the output by nothing.
const LONG_COPY : Int32 = 325

///|
/// The sixteen short distance codes, as the ring slot each names and the offset it
/// adds to it. Codes 0-3 are the last four distances; 4-9 are the six neighbours of
/// the newest; 10-15 the six neighbours of the one before it. The ring is newest
/// first, so this is also the order a search should try them in.
let cache_index : FixedArray[Int32] = [
  0, 1, 2, 3, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1,
]

///|
let cache_offset : FixedArray[Int32] = [
  0, 0, 0, 0, -1, 1, -2, 2, -3, 3, -1, 1, -2, 2, -3, 3,
]

///|
/// The copy length table, built once: the search asks for it per relaxation.
let copy_offsets_table : FixedArray[Int32] = offsets_of(copy_bits, 2)

///|
/// The ring every meta-block starts with, newest first.
///
/// The format's four initial distances are 16, 15, 11 and 4, and the newest of
/// them — the one short code 0 names before anything has been copied — is the last
/// of those. Writing the initial state in the other order shifts every short
/// distance by one slot, which a decoder forgives only up to the first copy.
let start_ring : FixedArray[Int32] = [4, 11, 15, 16]

///|
/// The prices one round of the search works from.
priv struct Prices {
  /// Per literal, indexed by context and byte: `64 * 256`.
  lit : FixedArray[Int32]
  /// The 704 command symbols.
  cmd : FixedArray[Int32]
  /// The 64 distance symbols.
  dist : FixedArray[Int32]
}

///|
/// The cheapest price of each symbol, from the codes the previous round's parse
/// produced.
///
/// This builds the same trees `write_block` will build — the same context
/// grouping, the same command alphabet — and reads the widths off them. An
/// estimate from -log2 of the frequency would be smoother, but it would also be a
/// different number than the one the block ends up paying, and the search only has
/// to be right about which of two steps is cheaper.
fn Prices::of(
  data : BytesView,
  at : Int32,
  span : Int32,
  steps : Array[Step],
  mode : Int32,
  contexts : Bool,
  insert_offsets : FixedArray[Int32],
  copy_offsets : FixedArray[Int32],
  distance_codes : Distances,
  reach : Int32,
) -> Prices {
  let ctx_hist = FixedArray::make(64 * 256, 0)
  let literals = FixedArray::make(256, 0)
  let lit_pos : Array[Int32] = []
  let offsets = FixedArray::make(64, 0)
  let ring = FixedArray::make(4, 0)
  ring[0] = 16
  ring[1] = 15
  ring[2] = 11
  ring[3] = 4
  let mut last = 0
  let mut cursor = at
  let mut tail = span
  for step in steps {
    tail -= step.insert + step.taken
  }
  let total_cmds = steps.length() + (if tail > 0 { 1 } else { 0 })
  let codes = FixedArray::make(if total_cmds > 0 { total_cmds } else { 1 }, 0)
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
      ctx_hist[literal_context(data, cursor + i, mode) * 256 + byte] += 1
      lit_pos.push(cursor + i)
    }
    cursor += step.insert + step.taken
    index += 1
  }
  for i in 0..<tail {
    let byte = data[cursor + i].to_int()
    literals[byte] += 1
    ctx_hist[literal_context(data, cursor + i, mode) * 256 + byte] += 1
    lit_pos.push(cursor + i)
  }
  if tail > 0 {
    let (insert_code, _) = length_code(insert_offsets, tail)
    let (copy_code, _) = length_code(copy_offsets, 2)
    codes[index] = command_code(insert_code, copy_code)
  }
  let lit = build_literal_codes(
    ctx_hist, literals, lit_pos, data, mode, contexts, false,
  )
  let lit_price = FixedArray::make(64 * 256, unseen_price)
  for c in 0..<64 {
    let tree = lit.trees[lit.map[c]]
    for b in 0..<256 {
      let width = tree.widths[b]
      lit_price[c * 256 + b] = if width > 0 {
        width * price_scale
      } else if tree.single {
        // A sub-alphabet with one symbol in it spends nothing to say which.
        0
      } else {
        unseen_price
      }
    }
  }
  let command_counts = FixedArray::make(704, 0)
  for i in 0..<total_cmds {
    command_counts[codes[i]] += 1
  }
  let command_tree = Tree::of(command_counts, 15)
  let cmd_price = FixedArray::make(704, 0)
  for s in 0..<704 {
    let width = command_tree.widths[s]
    cmd_price[s] = if width > 0 {
      width * price_scale
    } else if command_tree.single {
      0
    } else {
      unseen_price
    }
  }
  let distance_tree = Tree::of(offsets, 15)
  let dist_price = FixedArray::make(64, 0)
  for s in 0..<64 {
    let width = distance_tree.widths[s]
    dist_price[s] = if width > 0 {
      width * price_scale
    } else if distance_tree.single {
      0
    } else {
      unseen_price
    }
  }
  { lit: lit_price, cmd: cmd_price, dist: dist_price, }
}

///|
/// Every match worth considering at every position, gathered in one pass.
///
/// The chain is walked newest-first, so a candidate that beats the best length so
/// far is also the cheapest one that reaches that far: the list of candidates at a
/// position is increasing in both length and distance. A copy shorter than the
/// next candidate's is then priced at the nearer distance, which is what makes the
/// list worth more than its first entry.
///
/// The dictionary is probed at the same time — once per position, because the
/// probe hashes four bytes and three case modes and is the most expensive thing
/// the writer does per byte. The greedy parse only pays for it where it lands;
/// this pays for it everywhere, which is most of what quality 11 costs.
fn gather(
  data : BytesView,
  at : Int32,
  span : Int32,
  reach : Int32,
  depth : Int32,
  dictionary : Bool,
  blen : FixedArray[Int32],
  bdist : FixedArray[Int32],
  dwlen : FixedArray[Int32],
  dtaken : FixedArray[Int32],
  daddr : FixedArray[Int32],
) -> Unit {
  let table = FixedArray::make(1 << 16, -1)
  let chain = FixedArray::make(span, -1)
  let end = at + span
  let words = if dictionary { Some(DictIndex::build()) } else { None }
  let mut pos = at
  while pos + 4 <= end {
    let slot = pos - at
    let hash = hash_at(data, pos)
    let limit = if end - pos > 65536 { 65536 } else { end - pos }
    let mut candidate = table[hash]
    let mut best = 3
    let mut bucket = 0
    let mut seen = 0
    while candidate >= 0 && seen < depth && bucket < CANDIDATES {
      let away = pos - candidate
      if away <= 0 || away > reach {
        break
      }
      // The byte past the best match so far decides whether this candidate can
      // beat it, before a single byte is compared.
      if data[candidate + best] == data[pos + best] {
        let mut length = 0
        while length < limit && data[candidate + length] == data[pos + length] {
          length += 1
        }
        if length > best {
          blen[slot * CANDIDATES + bucket] = length
          bdist[slot * CANDIDATES + bucket] = away
          bucket += 1
          best = length
          if best >= limit {
            break
          }
        }
      }
      candidate = chain[candidate - at]
      seen += 1
    }
    match words {
      Some(index) => {
        let (word_len, taken, which, transform) = index.find(data, pos, end)
        if taken >= 4 {
          dwlen[slot] = word_len
          dtaken[slot] = taken
          daddr[slot] = DictIndex::address(word_len, which, transform)
        }
      }
      None => ()
    }
    chain[slot] = table[hash]
    table[hash] = pos
    pos += 1
  }
}
