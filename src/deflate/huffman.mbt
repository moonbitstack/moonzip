// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// How many bits the first-level look-ahead covers.
///
/// Eleven because that is what fits in a table small enough to stay resident: two
/// kilobytes of entries, so a decode is one load that hits the first level of the
/// cache. Codes longer than that are found by a second level of sixteen entries
/// hung off the first, which is one more load on the symbols that need it — and no
/// bit-at-a-time walk anywhere, which is what a single level would have left for
/// the deepest codes on a skewed alphabet.
const FAST_BITS : Int32 = 11

///|
const FAST_SIZE : Int32 = 2048

///|
/// The same bound as a mask, so that indexing the table is an and.
const FAST_MASK : Int32 = 2047

///|
/// How many bits the second level adds: fifteen is the deepest code the format
/// defines, so the remainder of a long code is at most four bits.
const SUB_BITS : Int32 = 15 - FAST_BITS

///|
const SUB_SIZE : Int32 = 1 << SUB_BITS

///|
/// A canonical Huffman code, held as the count of codes at each width and the
/// symbols in code order — which is all a bit-at-a-time decoder needs, and a
/// great deal less than a table (RFC 1951 §3.2.2).
priv struct Huffman {
  counts : FixedArray[Int32]
  symbols : FixedArray[Int32]
  /// The `FAST_BITS`-bit look-ahead. An entry is `symbol << 4 | width` when a code
  /// fits inside that many bits; `-(offset + 2)` when the prefix belongs to longer
  /// codes, which are found in `sub`; and -1 when no code of this code's alphabet
  /// starts with those bits, which is how a corrupt stream is caught.
  fast : FixedArray[Int32]
  /// The tails of the codes longer than the look-ahead, sixteen entries per
  /// prefix: `symbol << 4 | width`, or -1 for a tail no code names.
  sub : FixedArray[Int32]
}

///|
/// Build a code from the width assigned to each symbol. A width of zero means
/// the symbol is not in the code.
fn Huffman::of(lengths : FixedArray[Int32], n : Int32) -> Huffman {
  let counts = FixedArray::make(16, 0)
  for i in 0..<n {
    counts[lengths[i]] += 1
  }
  counts[0] = 0
  let offsets = FixedArray::make(16, 0)
  for width in 1..<16 {
    offsets[width] = offsets[width - 1] + counts[width - 1]
  }
  let symbols = FixedArray::make(if n > 0 { n } else { 1 }, 0)
  for i in 0..<n {
    if lengths[i] != 0 {
      symbols[offsets[lengths[i]]] = i
      offsets[lengths[i]] += 1
    }
  }
  let (fast, sub) = fast_table(counts, symbols)
  { counts, symbols, fast, sub, }
}

///|
/// The two-level look-ahead table.
///
/// A code goes out most significant bit first while everything else in the stream
/// goes out least significant first, so the value the reader sees for a code is
/// its bits reversed. Filling the first level means writing that reversed value
/// into every slot whose low bits agree with it. A slot no code reaches keeps -1 —
/// which is also the answer for a truncated stream, since the caller falls back to
/// the bit-at-a-time walk and gets `None` there.
fn fast_table(
  counts : FixedArray[Int32],
  symbols : FixedArray[Int32],
) -> (FixedArray[Int32], FixedArray[Int32]) {
  let table = FixedArray::make(FAST_SIZE, -1)
  let sub : Array[Int32] = []
  let mut code = 0
  let mut index = 0
  for width in 1..<16 {
    let count = counts[width]
    if count > 0 {
      if width <= FAST_BITS {
        let step = 1 << width
        for k in 0..<count {
          let flipped = reverse(code + k, width)
          let entry = (symbols[index + k] << 4) | width
          let mut slot = flipped
          while slot < FAST_SIZE {
            table[slot] = entry
            slot += step
          }
        }
      } else {
        for k in 0..<count {
          let flipped = reverse(code + k, width)
          let prefix = flipped & FAST_MASK
          let mut offset = table[prefix]
          if offset >= 0 || offset == -1 {
            // The first long code under this prefix takes the next free block of
            // tails; the ones after it share the block.
            offset = -(sub.length() + 2)
            table[prefix] = offset
            for _ in 0..<SUB_SIZE {
              sub.push(-1)
            }
          }
          let base = -offset - 2
          let entry = (symbols[index + k] << 4) | width
          let step = 1 << (width - FAST_BITS)
          let mut slot = (flipped >> FAST_BITS) & (SUB_SIZE - 1)
          while slot < SUB_SIZE {
            sub[base + slot] = entry
            slot += step
          }
        }
      }
    }
    index += count
    code = (code + count) << 1
  }
  (table, FixedArray::from_array(sub))
}

///|
/// The bits of a code in the order the stream carries them.
fn reverse(code : Int32, width : Int32) -> Int32 {
  let mut flipped = 0
  for i in 0..<width {
    flipped = (flipped << 1) | ((code >> i) & 1)
  }
  flipped
}

///|
/// Read one symbol: one lookup for a code of nine bits or fewer, and a bit at a
/// time past that.
///
/// The table answers the common case, and the fallback below is what it always
/// was. Codes of a given width are consecutive integers, and widths are assigned
/// shortest first, so "is this code one of the ones at this width" is a
/// subtraction — no table to build and no way for a malformed length list to
/// index out of one.
///
/// `-1` means the input ran out part-way through. The caller only calls this with
/// enough bytes buffered to finish the symbol, so in practice that means the stream
/// ended early — which the caller turns into the error it is.
fn Huffman::sym(self : Huffman, br : BitReader) -> Int32 {
  // The look-ahead, inlined: pull until the accumulator holds enough, look at the
  // low bits, and consume exactly the width the entry names. Nothing is taken
  // before the width is known, so the rest of the look-ahead stays where the next
  // symbol expects it and a stored block's align still sees only a partial byte.
  while br.held < FAST_BITS {
    if br.pos >= br.buf.length() {
      break
    }
    br.acc = br.acc | (br.buf.unsafe_get(br.pos).to_uint64() << br.held)
    br.pos += 1
    br.held += 8
  }
  if br.held >= FAST_BITS {
    let entry = self.fast.unsafe_get(br.acc.to_int() & FAST_MASK)
    if entry >= 0 {
      let width = entry & 0xF
      br.acc = br.acc >> width
      br.held -= width
      return entry >> 4
    }
    if entry < -1 && br.held >= 15 {
      let tail = self.sub.unsafe_get(
        -entry - 2 + ((br.acc.to_int() >> FAST_BITS) & (SUB_SIZE - 1)),
      )
      if tail >= 0 {
        let width = tail & 0xF
        br.acc = br.acc >> width
        br.held -= width
        return tail >> 4
      }
    }
  }
  let mut code = 0
  let mut first = 0
  let mut index = 0
  for width in 1..<16 {
    let bit = br.take(1)
    if bit < 0 {
      return -1
    }
    code = code | bit
    let count = self.counts[width]
    if code - first < count {
      return self.symbols[index + (code - first)]
    }
    index += count
    first = (first + count) << 1
    code = code << 1
  }
  -1
}

///|
/// The fixed literal/length code of §3.2.6, as a code and a width.
fn fixed_code(sym : Int32) -> (Int32, Int32) {
  if sym < 144 {
    (0x30 + sym, 8)
  } else if sym < 256 {
    (0x190 + (sym - 144), 9)
  } else if sym < 280 {
    (sym - 256, 7)
  } else {
    (0xC0 + (sym - 280), 8)
  }
}

///|
let fixed_litlen : Huffman = {
  let lengths = FixedArray::make(288, 8)
  for i in 144..<256 {
    lengths[i] = 9
  }
  for i in 256..<280 {
    lengths[i] = 7
  }
  Huffman::of(lengths, 288)
}

///|
let fixed_dist : Huffman = Huffman::of(FixedArray::make(30, 5), 30)

///|
/// The order the code-length code's own lengths are written in (§3.2.7), which
/// puts the lengths most likely to be zero last so they can be left out.
let length_order : FixedArray[Int32] = [
  16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
]

// ------------------------------------------------------- the widths of a code
