// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Which block types the writer may emit.
///
/// A DEFLATE stream is a run of blocks, and a block may be stored verbatim,
/// coded with the fixed Huffman table, or coded with a table of its own. All
/// three are ordinary DEFLATE; they differ only in size.
#derive(Eq, Debug)
pub(all) enum Blocks {
  /// Let the writer choose per block: it writes each candidate, measures, and
  /// keeps the smallest. This is what zlib does, and on the short bodies a
  /// response compressor sees the measurement usually lands on fixed — a
  /// dynamic block must carry its own code tables, which costs more than it
  /// saves on a few hundred bytes.
  Auto
  /// Fixed Huffman codes only. Exactly what this library wrote before 0.4.0,
  /// for a caller whose output bytes are pinned.
  Fixed
  /// Dynamic Huffman codes only: the writer must carry its own code tables.
  /// The largest output on text, and the reason to have it on at all.
  Dynamic
  /// No compression at all: the input verbatim in stored blocks. This is what
  /// `level = 0` means, and asking for it by name is the way to say it without
  /// going through a level.
  Stored
}

///|
pub extend Blocks with Eq::{equal, not_equal}

///|
pub extend Blocks with Debug::{to_repr}

///|
/// How the writer searches for matches inside a block.
///
/// `Greedy` takes the longest match at the position the parse lands on and jumps
/// to where it ends. It is the default, and it is the parse the output bytes have
/// been pinned to, so a caller who omits the strategy gets exactly what the writer
/// has always written.
///
/// `LongMatch` re-parses the block so that a copy is chosen for what it costs,
/// not for how long it is at the spot the walk happens to be at: a shorter copy
/// that leaves a longer one a few positions on is worth taking, and a copy that
/// the greedy walk cut off because a longer one came first is worth taking
/// instead. It searches harder and writes fewer bytes on text that repeats at more
/// than one period; on an incompressible body the two agree.
#derive(Eq, Debug)
pub(all) enum Strategy {
  /// The longest match at the position the parse lands on. The default.
  Greedy
  /// An optimal parse over the block: the cheapest way to reach the end, which is
  /// where a longer match is paid for rather than taken.
  LongMatch
  /// Deep forward dynamic-programming parse minimizing coded block bit length.
  Optimal
}

///|
pub extend Strategy with Eq::{equal, not_equal}

///|
pub extend Strategy with Debug::{to_repr}

///|
/// Compress into a DEFLATE stream, one block over the whole input.
///
/// LZ77 finds back-references with a hash chain over the window, capped so the
/// search stays linear in the input. `blocks` decides how the result is coded.
///
/// `level` runs 0 to 9 and means what it means in the format's reference: 0 stores the
/// input without compressing it, 9 searches hardest, and 6 is the default every
/// mainstream encoder uses. It sets how far back the match finder looks, with the
/// same numbers the reference tables give it.
///
/// `window` is how far a back-reference may reach — 32 KiB is the most DEFLATE
/// allows and the only value a reader can be assumed to handle. `chain` sets
/// the search depth directly for a caller who would rather not go through a
/// level.
///
/// `level=0` writes stored blocks, which is what "no compression" means
/// everywhere; `blocks` then has nothing to choose between.
pub fn deflate(
  data : BytesView,
  level~ : Int32 = 6,
  window~ : Int32 = 32768,
  chain? : Int32,
  blocks~ : Blocks = Auto,
  strategy? : Strategy,
) -> Bytes {
  guard level >= 0 && level <= 9 else {
    abort("deflate: level \{level} is not between 0 and 9")
  }
  window_bits_of(window)
  if level == 0 || blocks is Stored {
    return stored_blocks(data)
  }
  let buf = data.to_array()
  let (good, nice, standard) = settings_for(level)
  let finder = {
    depth: match chain {
      Some(given) => given
      None => standard
    },
    nice,
    good,
  }
  let bw = BitWriter::new()
  emit_block(
    bw,
    buf,
    data,
    0,
    buf.length(),
    window,
    finder,
    blocks,
    match strategy {
      Some(s) => s
      None => Greedy
    },
    true,
  )
  bw.finish()
}

///|
/// Decompress a raw DEFLATE stream.
///
/// All three block types: stored, fixed Huffman, and the dynamic Huffman blocks
/// that carry their own code tables — which is what zlib, gzip and every browser
/// actually emit, so a reader without them reads almost nothing.
///
/// `limit` bounds the output. A compressed stream says nothing about how much it
/// expands to, and a small one can expand to more memory than the machine has;
/// a reader handling input from elsewhere should say how much it is prepared to
/// hold. Unbounded by default, which is what every library does.
pub fn inflate(
  data : BytesView,
  limit? : Int32,
) -> Bytes raise @moonzip.Refused {
  let reader = Reader::new(limit?)
  // The reader hands bytes back as it goes; the one-shot caller wants all of
  // them at once. One push carries the whole stream, so the second piece is
  // almost always empty — and copying the first one into a fresh array to add
  // nothing to it is a megabyte and a half of memcpy per call for no reason.
  let first = reader.push(data)
  let more = reader.finish()
  if more.length() == 0 {
    first
  } else {
    let out : Array[Byte] = []
    for part in [first, more] {
      let at = out.length()
      out.resize(at + part.length(), b'\x00')
      for i in 0..<part.length() {
        out[at + i] = part[i]
      }
    }
    Bytes::from_array(out)
  }
}

// ------------------------------------------------------------------ the tables

///|
/// The base length for each length symbol 257–285 (RFC 1951 §3.2.5).
let length_base : FixedArray[Int32] = [
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83,
  99, 115, 131, 163, 195, 227, 258,
]

///|
let length_extra : FixedArray[Int32] = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5,
  5, 0,
]

///|
/// The base distance for each distance symbol 0–29.
let dist_base : FixedArray[Int32] = [
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
  1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
]

///|
let dist_extra : FixedArray[Int32] = [
  0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11,
  12, 12, 13, 13,
]

///|
let min_match : Int32 = 3

///|
let max_match : Int32 = 258

///|
/// How hard the match finder looks at each level: the search depth, the length
/// past which a match is good enough to stop looking, and the length past which
/// the search is cut to a quarter.
///
/// The numbers are zlib's own `configuration_table`, so that a level here means
/// what it means there. The two length bounds are most of what makes a level
/// fast: on a body where the same phrase recurs, every candidate reaches the
/// maximum copy length, and a finder that keeps walking a hundred and twenty-eight
/// of them to confirm it is a finder that spends its time proving it already had
/// the answer.

///|
/// What the match finder carries between positions: how deep to walk, when to
/// stop because the match is long enough, and when to walk a quarter as deep
/// because it is already good.
priv struct Finder {
  depth : Int32
  nice : Int32
  good : Int32
}

///|
/// A DEFLATE window is a power of two between 2^8 and 2^15 bytes (RFC 1951
/// §3.2.5). The WebSocket `permessage-deflate` extension negotiates it as a bit
/// count in that range, and a reader told one size must keep no other.
fn window_bits_of(window : Int32) -> Unit {
  guard window >= 256 && window <= 32768 else {
    abort("deflate: a \{window}-byte window is outside what DEFLATE allows")
  }
  guard (window & (window - 1)) == 0 else {
    abort("deflate: a \{window}-byte window is not a power of two")
  }
}

///|
/// The (good, nice, chain) triple zlib's level table gives: the length at which
/// the search starts cutting its depth, the length at which it stops, and the
/// depth.
fn settings_for(level : Int32) -> (Int32, Int32, Int32) {
  match level {
    0 => (0, 0, 0)
    1 => (0, 258, 4)
    2 => (0, 258, 8)
    3 => (0, 258, 32)
    4 => (0, 258, 16)
    5 => (0, 258, 32)
    6 => (0, 258, 128)
    7 => (0, 258, 256)
    8 => (0, 258, 1024)
    _ => (0, 258, 4096)
  }
}

///|
/// The length symbol a match length takes, for every length the format codes.
let length_index_of : FixedArray[Int32] = {
  let out = FixedArray::make(259, 28)
  let mut i = 0
  for len in 3..<259 {
    while i + 1 < 29 && length_base[i + 1] <= len {
      i += 1
    }
    out[len] = i
  }
  out
}

///|
/// The distance symbol a distance takes, for every distance a 32 KiB window
/// reaches. A table rather than a walk because this is asked twice per copy.
let distance_index_of : FixedArray[Int32] = {
  let out = FixedArray::make(32769, 29)
  let mut i = 0
  for dist in 1..<32769 {
    while i + 1 < 30 && dist_base[i + 1] <= dist {
      i += 1
    }
    out[dist] = i
  }
  out
}

///|
/// The base and the extra-bit count of each length symbol, in one word: the
/// reader asks both for every match it decodes, and two tables is two loads
/// through two pointers where one would do.
let length_info : FixedArray[Int32] = {
  let out = FixedArray::make(29, 0)
  for i in 0..<29 {
    out[i] = (length_base[i] << 5) | length_extra[i]
  }
  out
}

///|
/// The same for each distance symbol: base in the high bits, extra-bit count in
/// the low five, which holds every base the format defines.
let distance_info : FixedArray[Int32] = {
  let out = FixedArray::make(30, 0)
  for i in 0..<30 {
    out[i] = (dist_base[i] << 5) | dist_extra[i]
  }
  out
}

///|
/// The length symbol a match length takes.
fn length_index(len : Int32) -> Int32 {
  if len < 3 {
    0
  } else if len < 259 {
    length_index_of[len]
  } else {
    28
  }
}

///|
/// The distance symbol a distance takes.
fn distance_index(dist : Int32) -> Int32 {
  if dist < 1 {
    0
  } else if dist < 32769 {
    distance_index_of[dist]
  } else {
    29
  }
}

///|
/// Three bytes folded into a chain bucket.
fn hash3(buf : Array[Byte], i : Int32) -> Int32 {
  ((buf[i].to_int() << 10) ^ (buf[i + 1].to_int() << 5) ^ buf[i + 2].to_int()) &
  0x7FFF
}

// ------------------------------------------------------------------ the writer
