// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A prefix code the writer has decided on: the widths, the canonical codes, and
/// whether the whole alphabet is one symbol.
///
/// The last flag is not a micro-optimisation. A one-symbol code written in the
/// simple form consumes **no bits** — the reference builds a table entry with
/// width zero — so a writer that still writes a width-one code puts one bit in
/// the stream the reader will not take, and everything after it is garbage.
priv struct Tree {
  widths : FixedArray[Int32]
  codes : FixedArray[Int32]
  single : Bool
}

///|
fn Tree::of(freq : FixedArray[Int32], limit : Int32) -> Tree {
  let widths = code_lengths(freq, limit)
  let used : Array[Int32] = []
  for i in 0..<widths.length() {
    if widths[i] > 0 {
      used.push(i)
    }
  }
  // The simple form does not transmit widths: the reader derives them from the
  // *number* of symbols, and always hands the shortest one to the symbol it read
  // first. A writer that keeps the widths its own Huffman tree chose disagrees
  // with that as soon as the shortest symbol is not the lowest-numbered one —
  // and with four symbols it disagrees about all of them. So the simple spellings
  // are normalised here, once, for both sides.
  if used.length() == 0 {
    // An alphabet nothing uses still needs a code, because the format always
    // reads three of them.
    widths[0] = 1
    used.push(0)
  } else if used.length() == 2 {
    widths[used[0]] = 1
    widths[used[1]] = 1
  } else if used.length() == 3 {
    widths[used[0]] = 1
    widths[used[1]] = 2
    widths[used[2]] = 2
  } else if used.length() == 4 {
    for i in 0..<4 {
      widths[used[i]] = 2
    }
  }
  {
    widths,
    codes: canonical_codes(widths, widths.length()),
    single: used.length() == 1,
  }
}

///|
fn Tree::write(self : Tree, w : BitWriter, symbol : Int32) -> Unit {
  if self.single {
    return
  }
  write_code(w, self.widths, self.codes, symbol)
}

///|
/// One command: literals to copy verbatim, then a backward reference.
priv struct Step {
  insert : Int32
  /// The copy length the command carries. For a back-reference that is the number
  /// of bytes copied; for a dictionary reference it is the *word's* length, which
  /// is what selects the bucket, and the transform decides the rest.
  copy : Int32
  /// How many bytes of input this copy consumes. The same as `copy` except for a
  /// dictionary reference whose transform appends something.
  taken : Int32
  distance : Int32
  /// The dictionary address this copy refers to, or -1 for an ordinary
  /// back-reference. A dictionary copy's distance is not known until the writer
  /// reaches it, because it is measured from how much output exists by then.
  dict : Int32
}

///|
/// The window size, in the format's own encoding: 16 is a single zero bit, 17 is
/// three zeros, and everything else is a small offset from 8 or 17.
fn write_window(w : BitWriter, size : Int32) -> Unit {
  if size == 16 {
    w.put(0, 1)
  } else if size >= 18 {
    w.put(1, 1)
    w.put(size - 17, 3)
  } else if size == 17 {
    w.put(1, 1)
    w.put(0, 3)
    w.put(0, 3)
  } else {
    w.put(1, 1)
    w.put(0, 3)
    w.put(size - 8, 3)
  }
}

///|
/// The sixteen short distance codes, as the distances they name, given the ring of
/// the last four the stream used.
///
/// A repeated distance is the most common thing in a compressed stream by a wide
/// margin: the same word, the same tag, the same line. The format gives it a
/// two-bit code and a name in a four-deep history, and a writer that always spells
/// the distance out instead pays five to twenty bits for every one of them.
let distance_delta : FixedArray[Int32] = [-1, 1, -2, 2, -3, 3]

///|
/// The short code that names `distance`, or -1 when none does.
fn short_distance_code(
  distance : Int32,
  ring : FixedArray[Int32],
  last : Int32,
) -> Int32 {
  let newest = ring[(last - 1) & 3]
  let second = ring[(last - 2) & 3]
  if distance == newest {
    return 0
  }
  if distance == second {
    return 1
  }
  if distance == ring[(last - 3) & 3] {
    return 2
  }
  if distance == ring[(last - 4) & 3] {
    return 3
  }
  // The six neighbours of each: a copy one byte to the left of the last one is
  // still the same neighbourhood, and costs six bits instead of twenty.
  for k in 0..<6 {
    if distance == newest + distance_delta[k] && distance > 0 {
      return 4 + k
    }
  }
  for k in 0..<6 {
    if distance == second + distance_delta[k] && distance > 0 {
      return 10 + k
    }
  }
  -1
}

///|
/// Fold a copy's distance into the ring the way the decoder does.
///
/// A short code for the newest distance leaves the history where it was; every
/// other copy moves its distance to the front; a dictionary reference is not a
/// distance at all, and the ring never hears about it.
fn remember_distance(
  distance : Int32,
  code : Int32,
  dict : Bool,
  ring : FixedArray[Int32],
  last : Int32,
) -> Int32 {
  if dict || code == 0 {
    return last
  }
  ring[last & 3] = distance
  last + 1
}

///|
/// The command symbol for a copy that reuses the last distance, or -1 when the
/// pair has no such spelling.
///
/// The first two groups of the command alphabet mean "the distance is the one
/// before": the decoder reads no distance symbol at all, which is why a repeated
/// distance is the cheapest thing a writer can emit and an explicit short code 0
/// is not. The spelling exists only for short inserts and short copies — past
/// those the group holds other pairs — and when it does not exist the short code
/// is still available.
fn implicit_command_code(insert_code : Int32, copy_code : Int32) -> Int32 {
  if insert_code >= 8 || copy_code >= 16 {
    return -1
  }
  let bits64 = (copy_code & 7) | ((insert_code & 7) << 3)
  if copy_code < 8 {
    bits64
  } else {
    bits64 | 64
  }
}

///|
/// Rewrite each copy's distance to one the stream has just used, when the bytes
/// allow it.
///
/// The parse takes the longest match it can find, and the distance that match
/// happens to sit at is whatever the chain gave — often a fresh one, which costs
/// five to twenty bits to name. The same copy at a distance four entries back is
/// a two-bit code, and on a body with a little repetition the bytes are there:
/// the text two lines up and the text ten lines up are usually the same text.
/// This is the trade the format is built around, and taking it costs four
/// comparisons and a memcmp-free byte loop per copy.
fn cheapen(data : BytesView, at : Int32, steps : Array[Step]) -> Array[Step] {
  let ring = FixedArray::make(4, 0)
  ring[0] = 16
  ring[1] = 15
  ring[2] = 11
  ring[3] = 4
  let mut last = 0
  let mut cursor = at
  let out : Array[Step] = []
  for step in steps {
    let start = cursor + step.insert
    let mut chosen = step
    if step.dict < 0 {
      let newest = ring[(last - 1) & 3]
      let second = ring[(last - 2) & 3]
      // The newest distance first, then its neighbours, then the one before it:
      // the cheapest code first, and the first one that reproduces the copy wins.
      let candidates : Array[Int32] = [newest]
      for delta in distance_delta {
        candidates.push(newest + delta)
      }
      for delta in distance_delta {
        candidates.push(second + delta)
      }
      candidates.push(second)
      for candidate in candidates {
        if candidate > 0 && candidate <= start && candidate != step.distance {
          let mut same = true
          for k in 0..<step.copy {
            if data[start - candidate + k] != data[start + k] {
              same = false
              break
            }
          }
          if same {
            chosen = {
              insert: step.insert,
              copy: step.copy,
              taken: step.taken,
              distance: candidate,
              dict: -1,
            }
            break
          }
        }
      }
    }
    out.push(chosen)
    last = if chosen.dict >= 0 {
      last
    } else {
      ring[last & 3] = chosen.distance
      last + 1
    }
    cursor = start + step.taken
  }
  out
}

///|

///|
/// One compressed meta-block over `data[at ..< at + span)`.
///
/// The parse is the only choice this function makes. Greedy matching is what the
/// lower qualities do; the optimal search is asked for a second opinion when the
/// block is small enough to hold its tables, and every parse it proposes is
/// written out to a scratch writer to see which is genuinely smaller.
fn write_block(
  w : BitWriter,
  data : BytesView,
  at : Int32,
  span : Int32,
  reach : Int32,
  table : FixedArray[Int32],
  chain : FixedArray[Int32],
  depth : Int32,
  lazymatch : Bool,
  split : Bool,
  contexts : Bool,
  dictionary : Bool,
  optimal~ : Bool = false,
) -> Unit {
  let mode = if contexts { choose_mode(data, at, span) } else { 0 }
  let insert_offsets = offsets_of(insert_bits, 0)
  let copy_offsets = offsets_of(copy_bits, 2)
  let distance_codes = distances(0, 0, 64)
  let greedy = cheapen(
    data,
    at,
    parse(data, at, span, reach, table, chain, depth, lazymatch, dictionary),
  )
  if !(optimal && span <= OPTIMAL_LIMIT) {
    encode_block(
      w, data, at, span, reach, greedy, mode, split, contexts, insert_offsets, copy_offsets,
      distance_codes,
    )
    return
  }
  let mut best = greedy
  let mut fewest = 1 << 30
  // The greedy parse is on the list, so the search can only improve on it.
  let tries : Array[Array[Step]] = [greedy]
  for
    candidate in optimal_rounds(
      data, at, span, reach, depth, dictionary, mode, contexts, insert_offsets, copy_offsets,
      distance_codes, greedy, 3,
    ) {
    tries.push(candidate)
  }
  for candidate in tries {
    let scratch = BitWriter::new()
    encode_block(
      scratch, data, at, span, reach, candidate, mode, split, contexts, insert_offsets,
      copy_offsets, distance_codes,
    )
    let bits = scratch.count()
    if bits < fewest {
      fewest = bits
      best = candidate
    }
  }
  encode_block(
    w, data, at, span, reach, best, mode, split, contexts, insert_offsets, copy_offsets,
    distance_codes,
  )
}
